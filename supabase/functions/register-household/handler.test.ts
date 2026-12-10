// register-household/handler.test.ts
// Focused local unit & concurrency tests for registration security remediation:
//   1. Recovery beyond 500 Auth users (O(1) lookup, zero listUsers scan)
//   2. Ambiguous account-creation recovery & duplicate prevention
//   3. Per-IP rate limiting & trusted gateway IP extraction (anti-spoofing + short retention)
//   4. Existing per-phone & per-house limits preserved
//   5. Concurrent registration races (same phone, same house, per-IP burst)
//   6. Mixed-case and whitespace-normalized canonical house-number duplicate detection

import assert from "node:assert/strict";
import {
  extractTrustedClientIp,
  handleRegistrationRequest,
  normalizeHouseNumber,
  normalizeTrustedIp,
  type AuthUserRecord,
  type QueryResultLike,
  type RegistrationAdminClient,
  type RemoteAddrLike,
  type SelectChainLike,
  type UpdateChainLike,
} from "./handler.ts";

interface MockHouseRow {
  id: string;
  mahall_house_number: string;
  status: string;
  phone_number: string | null;
}

interface MockOpRow {
  operation_uuid: string;
  mahall_house_number: string;
  phone_number: string;
  auth_user_id: string | null;
  house_id: string | null;
  status: string;
  error_code: string | null;
  ip_address: string | null;
  created_at_ms: number;
}

interface MockIpEvent {
  ip_address: string;
  created_at_ms: number;
}

class InMemoryRegistrationBackend {
  nowMs = Date.parse("2026-12-08T15:30:00Z");
  seq = 0;

  houses: MockHouseRow[] = [];
  houseDetailsHouseIds = new Set<string>();
  memberHouseIds = new Set<string>();
  householdUsers: Array<{ user_id: string; house_id: string }> = [];
  userPhoneIdentities = new Map<string, string>(); // phone -> user_id
  operations: MockOpRow[] = [];
  ipEvents: MockIpEvent[] = [];
  pendingAuthCleanups: Array<Record<string, unknown>> = [];

  authUsers = new Map<string, AuthUserRecord & { deleted?: boolean }>();
  createUserCalls = 0;
  getUserByIdCalls = 0;
  deleteUserCalls = 0;
  listUsersCalls = 0;

  // Test fault-injection hooks
  onCreateUser?: (
    attrs: {
      email: string;
      password: string;
      user_metadata?: Record<string, unknown>;
    },
    commitUser: () => AuthUserRecord,
  ) => Promise<{
    data: { user: AuthUserRecord | null } | null;
    error: { message?: string; status?: number; code?: string } | null;
  }>;
  onGetUserById?: (
    uid: string,
    defaultFn: () => Promise<{
      data: { user: AuthUserRecord | null } | null;
      error: { message?: string; status?: number; code?: string } | null;
    }>,
  ) => Promise<{
    data: { user: AuthUserRecord | null } | null;
    error: { message?: string; status?: number; code?: string } | null;
  }>;
  onClaimRpc?: (
    params: Record<string, unknown>,
    defaultFn: () => Promise<QueryResultLike<unknown>>,
  ) => Promise<QueryResultLike<unknown>>;
  onRecoveryRpc?: (
    params: Record<string, unknown>,
    defaultFn: () => Promise<QueryResultLike<unknown>>,
  ) => Promise<QueryResultLike<unknown>>;
  onDeleteUser?: (uid: string) => Promise<{
    data?: unknown;
    error: { message?: string; status?: number; code?: string } | null;
  }>;
  onFindHouseRpc?: () => Promise<QueryResultLike<unknown>>;
  onPreAuthTableError?: { table: string; thrown?: boolean; code?: string };
  onRateLimitRpc?: (
    params: Record<string, unknown>,
    defaultFn: () => Promise<QueryResultLike<unknown>>,
  ) => Promise<QueryResultLike<unknown>>;
  onOpsUpdate?: (
    values: Record<string, unknown>,
    opUuid: string,
    defaultFn: () => QueryResultLike,
  ) => QueryResultLike;
  onOpsSelect?: (
    opUuid: string,
    filters: Array<[string, unknown]>,
    defaultFn: () => QueryResultLike,
  ) => QueryResultLike;
  claimRpcCalls = 0;

  nextUuid(): string {
    this.seq += 1;
    const hex = this.seq.toString(16).padStart(12, "0");
    return `00000000-0000-4000-8000-${hex}`;
  }

  seedAuthUsers(count: number, startPhone = 7000000000): void {
    for (let i = 0; i < count; i++) {
      const phone = String(startPhone + i);
      const id = this.nextUuid();
      const email = `${phone}@accounts.ramapuram-mahall.local`;
      this.authUsers.set(id, {
        id,
        email,
        user_metadata: {
          phone_number: phone,
          registration_operation_uuid: this.nextUuid(),
        },
      });
      this.userPhoneIdentities.set(phone, id);
    }
  }

  private findAuthUserByEmail(email: string): AuthUserRecord | null {
    const normalized = email.trim().toLowerCase();
    for (const user of this.authUsers.values()) {
      if (!user.deleted && user.email?.toLowerCase() === normalized) {
        return user;
      }
    }
    return null;
  }

  private createCanonicalHouseLookup(houseNumber: string): MockHouseRow | null {
    const clean = houseNumber.trim().toUpperCase();
    return (
      this.houses.find(
        (h) => h.mahall_house_number.trim().toUpperCase() === clean,
      ) ?? null
    );
  }

  private pruneExpiredIpEvents(retentionMs: number): void {
    const cutoff = this.nowMs - retentionMs;
    this.ipEvents = this.ipEvents.filter((e) => e.created_at_ms >= cutoff);
  }

  createClient(): RegistrationAdminClient {
    const backend = this;

    const client: RegistrationAdminClient & {
      auth: { admin: { listUsers?: () => never } };
    } = {
      async rpc(fn, params = {}) {
        if (fn === "check_and_record_registration_attempt") {
          const runDefault = (): Promise<QueryResultLike<unknown>> => {
            const cleanPhone = String(params.p_phone_number ?? "").trim();
            const cleanHouse = String(params.p_mahall_house_number ?? "")
              .trim()
              .toUpperCase();
            const cleanIp = normalizeTrustedIp(params.p_ip_address);
            if (!cleanPhone || !cleanHouse) {
              return Promise.resolve({
                data: { allowed: false, reason: "invalid_input" },
                error: null,
              });
            }
            if (!/^[6-9][0-9]{9}$/.test(cleanPhone)) {
              return Promise.resolve({
                data: { allowed: false, reason: "invalid_phone_format" },
                error: null,
              });
            }
            if (!cleanIp) {
              return Promise.resolve({
                data: { allowed: false, reason: "invalid_client_ip" },
                error: null,
              });
            }

            const windowMinutes = Number(params.p_window_minutes ?? 15);
            const maxPhone = Number(params.p_max_phone_attempts ?? 5);
            const maxHouse = Number(params.p_max_house_attempts ?? 5);
            const maxIp = Number(params.p_max_ip_attempts ?? 20);
            const windowMs = windowMinutes * 60_000;
            const retentionMs = Math.max(windowMinutes * 2, 60) * 60_000;
            const windowStart = backend.nowMs - windowMs;

            backend.pruneExpiredIpEvents(retentionMs);

            const ipAttempts = backend.ipEvents.filter(
              (e) => e.ip_address === cleanIp && e.created_at_ms >= windowStart,
            ).length;

            if (ipAttempts >= maxIp) {
              return Promise.resolve({
                data: {
                  allowed: false,
                  reason: "rate_limit_exceeded",
                  limit_scope: "ip",
                },
                error: null,
              });
            }

            backend.ipEvents.push({
              ip_address: cleanIp,
              created_at_ms: backend.nowMs,
            });

            const phoneAttempts = backend.operations.filter(
              (o) =>
                o.phone_number === cleanPhone &&
                o.created_at_ms >= windowStart &&
                o.error_code !== "rate_limit_exceeded",
            ).length;

            const houseAttempts = backend.operations.filter(
              (o) =>
                o.mahall_house_number === cleanHouse &&
                o.created_at_ms >= windowStart &&
                o.error_code !== "rate_limit_exceeded",
            ).length;

            const opUuid = backend.nextUuid();
            if (phoneAttempts >= maxPhone || houseAttempts >= maxHouse) {
              backend.operations.push({
                operation_uuid: opUuid,
                mahall_house_number: cleanHouse,
                phone_number: cleanPhone,
                auth_user_id: null,
                house_id: null,
                status: "failed",
                error_code: "rate_limit_exceeded",
                ip_address: null,
                created_at_ms: backend.nowMs,
              });
              return Promise.resolve({
                data: {
                  allowed: false,
                  reason: "rate_limit_exceeded",
                  limit_scope: phoneAttempts >= maxPhone ? "phone" : "house",
                  operation_uuid: opUuid,
                },
                error: null,
              });
            }

            backend.operations.push({
              operation_uuid: opUuid,
              mahall_house_number: cleanHouse,
              phone_number: cleanPhone,
              auth_user_id: null,
              house_id: null,
              status: "initiated",
              error_code: null,
              ip_address: null,
              created_at_ms: backend.nowMs,
            });
            return Promise.resolve({
              data: { allowed: true, operation_uuid: opUuid },
              error: null,
            });
          };

          if (backend.onRateLimitRpc) {
            return await backend.onRateLimitRpc(params, runDefault);
          }
          return await runDefault();
        }

        if (fn === "find_house_by_canonical_number") {
          if (backend.onFindHouseRpc) {
            return await backend.onFindHouseRpc();
          }
          const found = backend.createCanonicalHouseLookup(
            String(params.p_mahall_house_number ?? ""),
          );
          return { data: found ? { ...found } : null, error: null };
        }

        if (fn === "lookup_auth_user_for_registration_recovery") {
          const defaultRecovery = async (): Promise<QueryResultLike<unknown>> => {
            const opUuid = String(params.p_operation_uuid ?? "");
            const cleanPhone = String(params.p_phone_number ?? "").trim();
            const canonicalEmail = String(params.p_canonical_email ?? "")
              .trim()
              .toLowerCase();
            const legacyStaffEmail = `${cleanPhone}@staff.ramapuram-mahall.local`;

            const op = backend.operations.find((o) => o.operation_uuid === opUuid);
            if (!op || op.phone_number !== cleanPhone) {
              return {
                data: {
                  outcome: "invalid_operation",
                  auth_user_id: null,
                  matches_operation: false,
                },
                error: null,
              };
            }

            const existingAuth = backend.findAuthUserByEmail(canonicalEmail);
            if (existingAuth) {
              const metaOpUuid = String(
                existingAuth.user_metadata?.registration_operation_uuid ?? "",
              ).toLowerCase();
              if (metaOpUuid === opUuid.toLowerCase() || op.auth_user_id === existingAuth.id) {
                return {
                  data: {
                    outcome: "matched_operation",
                    auth_user_id: existingAuth.id,
                    matches_operation: true,
                  },
                  error: null,
                };
              }
              return {
                data: {
                  outcome: "duplicate_identity",
                  auth_user_id: null,
                  matches_operation: false,
                },
                error: null,
              };
            }

            if (backend.findAuthUserByEmail(legacyStaffEmail)) {
              return {
                data: {
                  outcome: "duplicate_identity",
                  auth_user_id: null,
                  matches_operation: false,
                },
                error: null,
              };
            }

            const identityUser = backend.userPhoneIdentities.get(cleanPhone);
            if (identityUser) {
              if (op.auth_user_id && identityUser === op.auth_user_id) {
                return {
                  data: {
                    outcome: "matched_operation",
                    auth_user_id: identityUser,
                    matches_operation: true,
                  },
                  error: null,
                };
              }
              return {
                data: {
                  outcome: "duplicate_identity",
                  auth_user_id: null,
                  matches_operation: false,
                },
                error: null,
              };
            }

            if (backend.houses.some((h) => h.phone_number === cleanPhone)) {
              return {
                data: {
                  outcome: "duplicate_identity",
                  auth_user_id: null,
                  matches_operation: false,
                },
                error: null,
              };
            }

            return {
              data: {
                outcome: "not_found",
                auth_user_id: null,
                matches_operation: false,
              },
              error: null,
            };
          };

          if (backend.onRecoveryRpc) {
            return await backend.onRecoveryRpc(params, defaultRecovery);
          }
          return await defaultRecovery();
        }

        if (fn === "claim_household_for_user") {
          const defaultClaim = async (): Promise<QueryResultLike<unknown>> => {
            const opUuid = String(params.p_operation_uuid ?? "");
            const authUserId = String(params.p_auth_user_id ?? "");
            const cleanPhone = String(params.p_phone_number ?? "").trim();
            const cleanHouse = String(params.p_mahall_house_number ?? "")
              .trim()
              .toUpperCase();

            const op = backend.operations.find((o) => o.operation_uuid === opUuid);
            if (!op || op.status !== "auth_created") {
              return {
                data: null,
                error: { code: "P0001", message: "Invalid operation state" },
              };
            }

            let house = backend.createCanonicalHouseLookup(cleanHouse);
            if (!house) {
              house = {
                id: backend.nextUuid(),
                mahall_house_number: cleanHouse,
                status: "unclaimed",
                phone_number: null,
              };
              backend.houses.push(house);
            }

            if (house.status !== "unclaimed" || house.phone_number !== null) {
              return {
                data: null,
                error: { code: "P0001", message: "House is not in unclaimed state" },
              };
            }
            if (backend.householdUsers.some((u) => u.house_id === house!.id)) {
              return {
                data: null,
                error: { code: "P0001", message: "House is already mapped to a user" },
              };
            }
            if (backend.householdUsers.some((u) => u.user_id === authUserId)) {
              return {
                data: null,
                error: { code: "P0001", message: "User is already mapped to a house" },
              };
            }
            const existingIdentity = backend.userPhoneIdentities.get(cleanPhone);
            if (existingIdentity && existingIdentity !== authUserId) {
              return {
                data: null,
                error: {
                  code: "P0001",
                  message: "Mobile number is already registered to another account",
                },
              };
            }

            backend.userPhoneIdentities.set(cleanPhone, authUserId);
            house.phone_number = cleanPhone;
            house.status = "draft";
            backend.householdUsers.push({ user_id: authUserId, house_id: house.id });
            op.status = "completed";
            op.house_id = house.id;

            return {
              data: {
                success: true,
                house_id: house.id,
                mahall_house_number: house.mahall_house_number,
                status: "draft",
              },
              error: null,
            };
          };

          if (backend.onClaimRpc) {
            return await backend.onClaimRpc(params, defaultClaim);
          }
          return await defaultClaim();
        }

        throw new Error(`Unexpected RPC call: ${fn}`);
      },

      from(table: string) {
        return {
          select(_cols?: string, opts?: { count?: string; head?: boolean }) {
            const filters: Array<[string, unknown]> = [];
            const execSelect = (): QueryResultLike => {
              if (backend.onPreAuthTableError?.table === table) {
                if (backend.onPreAuthTableError.thrown) {
                  throw new Error(`Simulated transport error on ${table}`);
                }
                return {
                  data: null,
                  count: null,
                  error: {
                    code: backend.onPreAuthTableError.code ?? "57014",
                    message: "Internal SQL detail that must not leak",
                  },
                };
              }

              if (opts?.head) {
                const houseId = filters.find(([c]) => c === "house_id")?.[1];
                if (table === "house_details") {
                  return {
                    data: null,
                    count: backend.houseDetailsHouseIds.has(String(houseId)) ? 1 : 0,
                    error: null,
                  };
                }
                if (table === "members") {
                  return {
                    data: null,
                    count: backend.memberHouseIds.has(String(houseId)) ? 1 : 0,
                    error: null,
                  };
                }
                if (table === "household_users") {
                  return {
                    data: null,
                    count: backend.householdUsers.filter(
                      (u) => u.house_id === houseId,
                    ).length,
                    error: null,
                  };
                }
              }

              if (table === "user_phone_identities") {
                const phoneFilter = filters.find(([c]) => c === "phone_number");
                if (phoneFilter) {
                  const userId = backend.userPhoneIdentities.get(
                    String(phoneFilter[1] ?? ""),
                  );
                  return {
                    data: userId ? { user_id: userId } : null,
                    error: null,
                  };
                }
                const userIdFilter = filters.find(([c]) => c === "user_id");
                if (userIdFilter) {
                  const targetUid = String(userIdFilter[1] ?? "");
                  for (const uid of backend.userPhoneIdentities.values()) {
                    if (uid === targetUid) {
                      return { data: { user_id: uid }, error: null };
                    }
                  }
                  return { data: null, error: null };
                }
                return { data: null, error: null };
              }
              if (table === "houses") {
                const phone = filters.find(([c]) => c === "phone_number")?.[1];
                const house =
                  backend.houses.find((h) => h.phone_number === phone) ?? null;
                return {
                  data: house ? { id: house.id } : null,
                  error: null,
                };
              }
              if (table === "household_users") {
                const uid = filters.find(([c]) => c === "user_id")?.[1];
                const mapping =
                  backend.householdUsers.find((u) => u.user_id === uid) ?? null;
                return { data: mapping ? { ...mapping } : null, error: null };
              }
              if (table === "household_registration_operations") {
                const opUuid = String(
                  filters.find(([c]) => c === "operation_uuid")?.[1] ?? "",
                );
                const defaultExecSelect = (): QueryResultLike => {
                  const op =
                    backend.operations.find((o) => o.operation_uuid === opUuid) ??
                    null;
                  return { data: op ? { ...op } : null, error: null };
                };
                if (backend.onOpsSelect) {
                  return backend.onOpsSelect(opUuid, filters, defaultExecSelect);
                }
                return defaultExecSelect();
              }
              return { data: null, error: null };
            };

            const chain: SelectChainLike = {
              eq(col: string, val: unknown) {
                filters.push([col, val]);
                return chain;
              },
              maybeSingle<T = Record<string, unknown>>() {
                return Promise.resolve(execSelect() as QueryResultLike<T>);
              },
              then(onfulfilled, onrejected) {
                return Promise.resolve(execSelect()).then(onfulfilled, onrejected);
              },
            };
            return chain;
          },

          update(values: Record<string, unknown>) {
            const filters: Array<[string, unknown]> = [];
            let returnSelected = false;
            const execUpdate = (): QueryResultLike => {
              if (table === "household_registration_operations") {
                const opUuid = String(
                  filters.find(([c]) => c === "operation_uuid")?.[1] ?? "",
                );
                const defaultExecUpdate = (): QueryResultLike => {
                  const op = backend.operations.find(
                    (o) => o.operation_uuid === opUuid,
                  );
                  if (op) {
                    if ("auth_user_id" in values) {
                      op.auth_user_id = values.auth_user_id as string | null;
                    }
                    if ("status" in values) op.status = String(values.status);
                    if ("error_code" in values) {
                      op.error_code = values.error_code as string | null;
                    }
                  }
                  return {
                    data: returnSelected && op ? { ...op } : null,
                    error: null,
                  };
                };
                if (backend.onOpsUpdate) {
                  return backend.onOpsUpdate(values, opUuid, defaultExecUpdate);
                }
                return defaultExecUpdate();
              }
              return { data: null, error: null };
            };

            const selectChain: SelectChainLike = {
              eq(col: string, val: unknown) {
                filters.push([col, val]);
                return selectChain;
              },
              maybeSingle<T = Record<string, unknown>>() {
                return Promise.resolve(execUpdate() as QueryResultLike<T>);
              },
              then(onfulfilled, onrejected) {
                return Promise.resolve(execUpdate()).then(onfulfilled, onrejected);
              },
            };

            const updateChain: UpdateChainLike = {
              eq(col: string, val: unknown) {
                filters.push([col, val]);
                return updateChain;
              },
              select() {
                returnSelected = true;
                return selectChain;
              },
              then(onfulfilled, onrejected) {
                return Promise.resolve(execUpdate()).then(onfulfilled, onrejected);
              },
            };
            return updateChain;
          },

          insert(values: Record<string, unknown> | Record<string, unknown>[]) {
            if (table === "pending_auth_cleanups") {
              const items = Array.isArray(values) ? values : [values];
              backend.pendingAuthCleanups.push(...items);
            }
            return Promise.resolve({ data: null, error: null });
          },
        };
      },

      auth: {
        admin: {
          async createUser(attrs) {
            backend.createUserCalls += 1;
            const commitUser = (): AuthUserRecord => {
              const id = backend.nextUuid();
              const user: AuthUserRecord = {
                id,
                email: attrs.email.toLowerCase(),
                user_metadata: { ...(attrs.user_metadata ?? {}) },
              };
              backend.authUsers.set(id, user);
              return user;
            };

            if (backend.onCreateUser) {
              return await backend.onCreateUser(attrs, commitUser);
            }

            if (backend.findAuthUserByEmail(attrs.email)) {
              return {
                data: { user: null },
                error: {
                  code: "email_exists",
                  status: 422,
                  message: "A user with this email address has already been registered",
                },
              };
            }

            const user = commitUser();
            return { data: { user }, error: null };
          },

          async getUserById(uid: string) {
            backend.getUserByIdCalls += 1;
            const defaultFn = async () => {
              const user = backend.authUsers.get(uid);
              if (!user || user.deleted) {
                return {
                  data: { user: null },
                  error: { code: "user_not_found", status: 404, message: "Not found" },
                };
              }
              return { data: { user }, error: null };
            };
            if (backend.onGetUserById) {
              return await backend.onGetUserById(uid, defaultFn);
            }
            return await defaultFn();
          },

          async deleteUser(uid: string) {
            backend.deleteUserCalls += 1;
            if (backend.onDeleteUser) {
              return await backend.onDeleteUser(uid);
            }
            const existing = backend.authUsers.get(uid);
            if (existing) {
              existing.deleted = true;
            }
            return Promise.resolve({ data: null, error: null });
          },

          listUsers() {
            backend.listUsersCalls += 1;
            throw new Error("listUsers scan must not be called");
          },
        },
      },
    };

    return client;
  }
}

function makeRequest(
  body: Record<string, unknown>,
  headers: Record<string, string> = {},
): Request {
  return new Request("https://example.supabase.co/functions/v1/register-household", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      ...headers,
    },
    body: JSON.stringify(body),
  });
}

function invokeHandler(
  backend: InMemoryRegistrationBackend,
  req: Request,
  remoteAddr: RemoteAddrLike | null = {
    transport: "tcp",
    hostname: "198.51.100.1",
  },
): Promise<Response> {
  return handleRegistrationRequest(req, {
    createAdminClient: () => backend.createClient(),
    remoteAddr,
  });
}

Deno.test("1. Recovers ambiguous Auth creation beyond 500 users in O(1) without listUsers scan", async () => {
  const backend = new InMemoryRegistrationBackend();
  backend.seedAuthUsers(1600);

  let injectedUserId: string | null = null;
  backend.onCreateUser = async (_attrs, commitUser) => {
    // GoTrue persists user #1601, then response fails/times out ambiguously
    const created = commitUser();
    injectedUserId = created.id;
    return {
      data: null,
      error: { message: "Upstream gateway timeout", status: 504 },
    };
  };

  const res = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-1601",
        phone_number: "9876543210",
        password: "secretPassword",
        confirm_password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.50" },
    ),
  );

  const payload = await res.json();
  assert.equal(res.status, 201);
  assert.equal(payload.success, true);
  assert.equal(payload.mahall_house_number, "H-1601");
  assert.equal(backend.listUsersCalls, 0);
  assert.equal(backend.getUserByIdCalls, 1);
  assert.equal(backend.authUsers.size, 1601);
  assert.equal(backend.userPhoneIdentities.get("9876543210"), injectedUserId);
});

Deno.test("2. Ambiguous Auth creation recovery prevents duplicate Auth accounts across mismatched/missing UUIDs", async () => {
  const backend = new InMemoryRegistrationBackend();
  backend.seedAuthUsers(650);

  // User #651 already exists in Auth with target phone's email, without user_phone_identities entry
  const orphanId = backend.nextUuid();
  backend.authUsers.set(orphanId, {
    id: orphanId,
    email: "9123456789@accounts.ramapuram-mahall.local",
    user_metadata: {
      phone_number: "9123456789",
      registration_operation_uuid: backend.nextUuid(),
    },
  });

  // Simulate ambiguous error without email_exists code (must still identify duplicate via O(1) lookup)
  backend.onCreateUser = async () => ({
    data: { user: null },
    error: { message: "Ambiguous auth failure", status: 500 },
  });

  const res = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-999",
        phone_number: "9123456789",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.51" },
    ),
  );

  const payload = await res.json();
  assert.equal(res.status, 400);
  assert.match(payload.error, /Unable to register with this mobile number/);
  assert.equal(backend.listUsersCalls, 0);
  assert.equal(backend.authUsers.size, 651);
  assert.equal(backend.operations[0].error_code, "phone_already_registered");
  assert.equal(backend.houses.length, 0);

  // If recovery lookup confirms matched_operation but getUserById transiently fails, fail 500 unconfirmed
  const backend2 = new InMemoryRegistrationBackend();
  backend2.onCreateUser = async (_attrs, commitUser) => {
    commitUser();
    return { data: null, error: { status: 504, message: "Timeout" } };
  };
  backend2.onGetUserById = async () => ({
    data: { user: null },
    error: { status: 503, message: "Auth temporarily unavailable" },
  });

  const res2 = await invokeHandler(
    backend2,
    makeRequest(
      {
        mahall_house_number: "H-888",
        phone_number: "9123456780",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.52" },
    ),
  );
  assert.equal(res2.status, 500);
  assert.equal(backend2.operations[0].error_code, "auth_creation_unconfirmed");
  assert.equal(backend2.createUserCalls, 1);
});

Deno.test("3. Enforces per-IP throttling, ignores spoofable headers, and applies short retention", async () => {
  const backend = new InMemoryRegistrationBackend();

  // Verify spoofable X-Forwarded-For & X-Real-IP headers are ignored and cannot bypass IP limits
  assert.equal(
    extractTrustedClientIp(
      makeRequest(
        {},
        {
          "x-forwarded-for": "8.8.8.8",
          "x-real-ip": "8.8.4.4",
        },
      ),
      null,
    ),
    null,
  );

  // Fail-closed 503 when neither cf-connecting-ip nor remoteAddr is present (even with spoofed XFF)
  const missingOriginRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-1",
        phone_number: "9876500001",
        password: "secretPassword",
      },
      {
        "x-forwarded-for": "1.2.3.4",
        "x-real-ip": "5.6.7.8",
      },
    ),
    null,
  );
  assert.equal(missingOriginRes.status, 503);

  // Fail-closed 503 when cf-connecting-ip is malformed comma-list (must NOT fall back to remoteAddr)
  const malformedCfRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-2",
        phone_number: "9876500002",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "1.2.3.4, 5.6.7.8" },
    ),
    { transport: "tcp", hostname: "198.51.100.2" },
  );
  assert.equal(malformedCfRes.status, 503);

  // Canonicalizes IPv4-mapped IPv6 and uppercase IPv6 uniformly
  assert.equal(normalizeTrustedIp("::ffff:203.0.113.5"), "203.0.113.5");
  assert.equal(normalizeTrustedIp("2001:0DB8::1"), "2001:db8::1");

  // Send 20 requests from same trusted gateway IP (rotating phones, houses, and spoofed headers)
  for (let i = 0; i < 20; i++) {
    const phone = `987651${String(i).padStart(4, "0")}`;
    const res = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: `H-IP-${i}`,
          phone_number: phone,
          password: "secretPassword",
        },
        {
          "cf-connecting-ip": "::ffff:203.0.113.99",
          "x-forwarded-for": `192.0.2.${i + 1}`,
          "x-real-ip": `198.51.100.${i + 1}`,
        },
      ),
    );
    assert.equal(res.status, 201, `Attempt ${i + 1} should succeed`);
  }

  // 21st attempt from canonicalized IPv4 string must hit per-IP limit (429) without creating Auth user
  const throttledRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-IP-21",
        phone_number: "9876519999",
        password: "secretPassword",
      },
      {
        "cf-connecting-ip": "203.0.113.99",
        "x-forwarded-for": "10.0.0.99",
      },
    ),
  );
  assert.equal(throttledRes.status, 429);
  assert.equal(throttledRes.headers.get("Retry-After"), "900");
  assert.equal(backend.createUserCalls, 20);
  assert.equal(backend.operations.length, 20);
  assert.ok(backend.operations.every((op) => op.ip_address === null));

  // Verify short retention cleanup removes expired IP records after window + retention elapses
  backend.nowMs += 61 * 60_000;
  const afterWindowRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-IP-22",
        phone_number: "9876518888",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.99" },
    ),
  );
  assert.equal(afterWindowRes.status, 201);
  assert.equal(backend.ipEvents.length, 1);
});

Deno.test("4. Preserves existing per-phone (5) and per-house (5) rate limits across distinct IPs", async () => {
  const backend = new InMemoryRegistrationBackend();
  // Seed already-claimed house so house fails cleanly without creating Auth users
  backend.houses.push({
    id: backend.nextUuid(),
    mahall_house_number: "H-EXISTING",
    status: "approved",
    phone_number: "9000000001",
  });

  // 5 attempts on same phone across 5 different IPs -> 6th blocked (429)
  for (let i = 0; i < 5; i++) {
    const res = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: "H-EXISTING",
          phone_number: "9888888881",
          password: "secretPassword",
        },
        { "cf-connecting-ip": `203.0.113.${i + 1}` },
      ),
    );
    assert.equal(res.status, 400);
  }
  const phoneBlocked = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-OTHER",
        phone_number: "9888888881",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.99" },
    ),
  );
  assert.equal(phoneBlocked.status, 429);

  // Seed separate claimed house for house-limit loop so phone-limit checks don't exhaust it first
  backend.houses.push({
    id: backend.nextUuid(),
    mahall_house_number: "H-HOUSE-LIMIT",
    status: "approved",
    phone_number: "9000000002",
  });

  // 5 attempts on same canonical house number across different phones/IPs -> 6th blocked (429)
  for (let i = 0; i < 5; i++) {
    const res = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: i % 2 === 0 ? " h-house-limit " : "H-HOUSE-LIMIT",
          phone_number: `977777770${i}`,
          password: "secretPassword",
        },
        { "cf-connecting-ip": `198.51.100.${i + 10}` },
      ),
    );
    assert.equal(res.status, 400);
  }
  const houseBlocked = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "  h-house-limit\t",
        phone_number: "9777777799",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "198.51.100.200" },
    ),
  );
  assert.equal(houseBlocked.status, 429);
});

Deno.test("5. Handles concurrent registration races safely without duplicate Auth users or orphaned racers", async () => {
  // 5a: Concurrent registrations for same phone number across IPs
  const backendSamePhone = new InMemoryRegistrationBackend();
  const samePhoneResults = await Promise.all(
    Array.from({ length: 4 }, (_, idx) =>
      invokeHandler(
        backendSamePhone,
        makeRequest(
          {
            mahall_house_number: `H-RACE-${idx}`,
            phone_number: "9666666666",
            password: "secretPassword",
          },
          { "cf-connecting-ip": `203.0.113.${idx + 10}` },
        ),
      )),
  );
  const statusesPhone = samePhoneResults.map((r) => r.status).sort();
  assert.equal(statusesPhone.filter((s) => s === 201).length, 1);
  assert.equal(
    Array.from(backendSamePhone.authUsers.values()).filter((u) => !u.deleted)
      .length,
    1,
  );
  assert.equal(backendSamePhone.householdUsers.length, 1);

  // 5b: Concurrent registrations with different phones targeting same canonical house number (" h-race-house " vs "H-RACE-HOUSE")
  const backendSameHouse = new InMemoryRegistrationBackend();
  const sameHouseResults = await Promise.all(
    [
      { house: " h-race-house ", phone: "9555555501", ip: "198.51.100.1" },
      { house: "H-RACE-HOUSE", phone: "9555555502", ip: "198.51.100.2" },
    ].map((item) =>
      invokeHandler(
        backendSameHouse,
        makeRequest(
          {
            mahall_house_number: item.house,
            phone_number: item.phone,
            password: "secretPassword",
          },
          { "cf-connecting-ip": item.ip },
        ),
      )),
  );
  assert.deepEqual(
    sameHouseResults.map((r) => r.status).sort(),
    [201, 400],
  );
  assert.equal(backendSameHouse.householdUsers.length, 1);
  // Losing concurrent racer compensated its Auth user instead of leaving an orphan
  assert.equal(backendSameHouse.deleteUserCalls, 1);
  assert.equal(
    Array.from(backendSameHouse.authUsers.values()).filter((u) => !u.deleted)
      .length,
    1,
  );
  assert.ok(backendSameHouse.operations.some((o) => o.status === "compensated"));

  // 5c: Burst concurrency from a single IP respects per-IP limit (20 max)
  const backendBurst = new InMemoryRegistrationBackend();
  const burstResults = await Promise.all(
    Array.from({ length: 25 }, (_, i) =>
      invokeHandler(
        backendBurst,
        makeRequest(
          {
            mahall_house_number: `H-BURST-${i}`,
            phone_number: `944440${String(i).padStart(4, "0")}`,
            password: "secretPassword",
          },
          { "cf-connecting-ip": "203.0.113.250" },
        ),
      )),
  );
  assert.equal(burstResults.filter((r) => r.status === 201).length, 20);
  assert.equal(burstResults.filter((r) => r.status === 429).length, 5);
});

Deno.test("6. Normalizes mixed-case and whitespace house numbers across precheck, claim, and post-error verification", async () => {
  assert.equal(normalizeHouseNumber("  rm_101 \n"), "RM_101");

  const backend = new InMemoryRegistrationBackend();
  // Seed lowercase/untrimmed ineligible house containing '_' (proving literal canonical match, not wildcard)
  const existingId = backend.nextUuid();
  backend.houses.push({
    id: existingId,
    mahall_house_number: "  rm_101 ",
    status: "unclaimed",
    phone_number: null,
  });
  backend.houseDetailsHouseIds.add(existingId);

  // Attempt with uppercase variant must match canonical house in pre-check BEFORE creating any Auth user
  const dupRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "\tRM_101 ",
        phone_number: "9333333331",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.70" },
    ),
  );
  assert.equal(dupRes.status, 400);
  assert.equal(backend.createUserCalls, 0);
  assert.equal(backend.operations[0].error_code, "house_ineligible");

  // Eligible unclaimed lowercase official house should succeed cleanly with whitespace/uppercase input
  const eligibleId = backend.nextUuid();
  backend.houses.push({
    id: eligibleId,
    mahall_house_number: "rm-202",
    status: "unclaimed",
    phone_number: null,
  });

  const okRes = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "  RM-202  ",
        phone_number: "9333333332",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.71" },
    ),
  );
  const okPayload = await okRes.json();
  assert.equal(okRes.status, 201);
  assert.equal(okPayload.house_id, eligibleId);
  assert.equal(okPayload.mahall_house_number, "rm-202");
});

Deno.test("7. Concurrent archived-house race compensates losing Auth user safely without touching existing users", async () => {
  const backend = new InMemoryRegistrationBackend();
  const archivedHouseId = backend.nextUuid();
  backend.houses.push({
    id: archivedHouseId,
    mahall_house_number: "H-ARCHIVE-RACE",
    status: "unclaimed",
    phone_number: null,
  });

  // Seed unrelated pre-existing Auth user to confirm only losing op's user is deleted
  backend.seedAuthUsers(1, 9100000000);
  const existingUid = Array.from(backend.authUsers.keys())[0];

  backend.onClaimRpc = async (_params, defaultFn) => {
    // Staff archives the house concurrently before claim commits -> status='archived', phone_number=null
    backend.houses[0].status = "archived";
    backend.houses[0].phone_number = null;
    return await defaultFn();
  };

  const res = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-ARCHIVE-RACE",
        phone_number: "9111111111",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.80" },
    ),
  );

  assert.equal(res.status, 400);
  assert.equal(backend.deleteUserCalls, 1);
  assert.equal(backend.operations[0].status, "compensated");
  assert.equal(backend.authUsers.get(existingUid)?.deleted, undefined);
  assert.equal(
    Array.from(backend.authUsers.values()).filter((u) => !u.deleted).length,
    1,
  );
});

Deno.test("8. Supports remoteAddr-only fallback without cf-connecting-ip and enforces per-IP limits", async () => {
  const backend = new InMemoryRegistrationBackend();

  for (let i = 0; i < 20; i++) {
    const res = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: `H-PEER-${i}`,
          phone_number: `922220${String(i).padStart(4, "0")}`,
          password: "secretPassword",
        },
        {
          // Spoofable headers must be ignored even when cf-connecting-ip is absent
          "x-forwarded-for": `10.10.0.${i + 1}`,
          "x-real-ip": `172.16.0.${i + 1}`,
        },
      ),
      { transport: "tcp", hostname: "198.51.100.77" },
    );
    assert.equal(res.status, 201);
  }

  // 21st request from ::ffff:-mapped equivalent of the same socket peer must hit IP 429
  const blocked = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-PEER-21",
        phone_number: "9222209999",
        password: "secretPassword",
      },
      { "x-forwarded-for": "8.8.8.8" },
    ),
    { transport: "tcp", hostname: "::ffff:198.51.100.77" },
  );
  assert.equal(blocked.status, 429);
  assert.equal(blocked.headers.get("Retry-After"), "900");
  assert.equal(backend.createUserCalls, 20);
});

Deno.test("9. Recovers 201 on post-claim read-back when claim RPC succeeds in DB before transport failure", async () => {
  const backend = new InMemoryRegistrationBackend();
  const houseId = backend.nextUuid();
  backend.houses.push({
    id: houseId,
    mahall_house_number: "rm-303",
    status: "unclaimed",
    phone_number: null,
  });

  backend.onClaimRpc = async (_params, defaultFn) => {
    const result = await defaultFn();
    assert.equal(result.error, null);
    throw new Error("Connection reset after commit");
  };

  const res = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "  RM-303 ",
        phone_number: "9333300303",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.81" },
    ),
  );
  const payload = await res.json();
  assert.equal(res.status, 201);
  assert.equal(payload.house_id, houseId);
  assert.equal(payload.mahall_house_number, "rm-303");
  assert.equal(backend.deleteUserCalls, 0);
  assert.equal(backend.operations[0].status, "completed");
});

Deno.test("10. Uncertain claim failures preserve the newly created Auth user", async () => {
  // 10a: Thrown transport exception when operation stays auth_created
  const backendThrown = new InMemoryRegistrationBackend();
  backendThrown.onClaimRpc = async () => {
    throw new Error("Socket hangup before commit");
  };
  const thrownRes = await invokeHandler(
    backendThrown,
    makeRequest(
      {
        mahall_house_number: "H-UNCERTAIN-1",
        phone_number: "9444411111",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.82" },
    ),
  );
  assert.equal(thrownRes.status, 500);
  assert.equal(backendThrown.deleteUserCalls, 0);
  assert.equal(backendThrown.authUsers.size, 1);

  // 10b: Non-definitive PostgreSQL connection/statement-timeout SQLSTATE (08006 / 40003)
  for (const sqlState of ["08006", "40003"]) {
    const backendSql = new InMemoryRegistrationBackend();
    backendSql.onClaimRpc = async () => ({
      data: null,
      error: { code: sqlState, message: "Uncertain RPC state" },
    });
    const res = await invokeHandler(
      backendSql,
      makeRequest(
        {
          mahall_house_number: `H-UNCERTAIN-${sqlState}`,
          phone_number: "9444422222",
          password: "secretPassword",
        },
        { "cf-connecting-ip": "203.0.113.83" },
      ),
    );
    assert.equal(res.status, 500);
    assert.equal(backendSql.deleteUserCalls, 0);
    assert.equal(backendSql.authUsers.size, 1);
  }
});

Deno.test("11. Failed deleteUser during claim compensation records pending_auth_cleanups", async () => {
  const backend = new InMemoryRegistrationBackend();
  const houseId = backend.nextUuid();
  backend.houses.push({
    id: houseId,
    mahall_house_number: "H-CLEANUP-FAIL",
    status: "unclaimed",
    phone_number: null,
  });

  backend.onClaimRpc = async () => ({
    data: null,
    error: { code: "P0001", message: "Claim rejected" },
  });
  backend.onDeleteUser = async () => ({
    data: null,
    error: { status: 503, message: "GoTrue delete timeout" },
  });

  const res = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-CLEANUP-FAIL",
        phone_number: "9555511111",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.84" },
    ),
  );

  assert.equal(res.status, 500);
  assert.equal(backend.deleteUserCalls, 1);
  assert.equal(backend.operations[0].status, "compensation_failed");
  assert.equal(backend.operations[0].error_code, "compensation_delete_failed");
  assert.equal(backend.pendingAuthCleanups.length, 1);
  assert.deepEqual(
    {
      auth_user_id: backend.pendingAuthCleanups[0].auth_user_id,
      house_id: backend.pendingAuthCleanups[0].house_id,
      reason: backend.pendingAuthCleanups[0].reason,
      status: backend.pendingAuthCleanups[0].status,
      attempts: backend.pendingAuthCleanups[0].attempts,
    },
    {
      auth_user_id: backend.operations[0].auth_user_id,
      house_id: houseId,
      reason: "claim_compensation",
      status: "failed",
      attempts: 1,
    },
  );
});

Deno.test("12. getUserById email or registration_operation_uuid mismatch refuses recovery", async () => {
  // 12a: Wrong email returned by getUserById
  const backendEmailMismatch = new InMemoryRegistrationBackend();
  backendEmailMismatch.onCreateUser = async (_attrs, commitUser) => {
    commitUser();
    return { data: null, error: { status: 504, message: "Gateway timeout" } };
  };
  backendEmailMismatch.onGetUserById = async (uid, defaultFn) => {
    const res = await defaultFn();
    return {
      data: {
        user: {
          ...res.data!.user!,
          id: uid,
          email: "someone-else@accounts.ramapuram-mahall.local",
        },
      },
      error: null,
    };
  };
  const emailRes = await invokeHandler(
    backendEmailMismatch,
    makeRequest(
      {
        mahall_house_number: "H-MISMATCH-1",
        phone_number: "9666611111",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.85" },
    ),
  );
  assert.equal(emailRes.status, 500);
  assert.equal(backendEmailMismatch.createUserCalls, 1);
  assert.equal(
    backendEmailMismatch.operations[0].error_code,
    "auth_creation_unconfirmed",
  );
  assert.equal(backendEmailMismatch.householdUsers.length, 0);

  // 12b: Wrong registration_operation_uuid returned by getUserById
  const backendOpMismatch = new InMemoryRegistrationBackend();
  backendOpMismatch.onCreateUser = async (_attrs, commitUser) => {
    commitUser();
    return { data: null, error: { status: 504, message: "Gateway timeout" } };
  };
  backendOpMismatch.onGetUserById = async (uid, defaultFn) => {
    const res = await defaultFn();
    return {
      data: {
        user: {
          ...res.data!.user!,
          id: uid,
          user_metadata: {
            registration_operation_uuid: backendOpMismatch.nextUuid(),
          },
        },
      },
      error: null,
    };
  };
  const opRes = await invokeHandler(
    backendOpMismatch,
    makeRequest(
      {
        mahall_house_number: "H-MISMATCH-2",
        phone_number: "9666622222",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.86" },
    ),
  );
  assert.equal(opRes.status, 500);
  assert.equal(backendOpMismatch.createUserCalls, 1);
  assert.equal(
    backendOpMismatch.operations[0].error_code,
    "auth_creation_unconfirmed",
  );
  assert.equal(backendOpMismatch.householdUsers.length, 0);
});

Deno.test("13. Normalizes hex IPv4-mapped IPv6 addresses and rejects malformed IPs", async () => {
  assert.equal(normalizeTrustedIp("::ffff:cb00:7105"), "203.0.113.5");
  assert.equal(normalizeTrustedIp("::FFFF:CB00:7105"), "203.0.113.5");
  assert.equal(normalizeTrustedIp("203.0.113.1/24"), null);
  assert.equal(normalizeTrustedIp("203.0.113.1:443"), null);
  assert.equal(normalizeTrustedIp("fe80::1%eth0"), null);
  assert.equal(normalizeTrustedIp("1.2.3.4, 5.6.7.8"), null);
  assert.equal(normalizeTrustedIp(""), null);

  const backend = new InMemoryRegistrationBackend();
  for (const badIp of ["203.0.113.1/24", "203.0.113.1:443", "fe80::1%eth0"]) {
    const badRes = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: "H-BAD-IP",
          phone_number: "9777711111",
          password: "secretPassword",
        },
        { "cf-connecting-ip": badIp },
      ),
    );
    assert.equal(badRes.status, 503);
  }

  // Hex ::ffff:cb00:7105 shares the same 20/15m IP bucket as dotted 203.0.113.5
  for (let i = 0; i < 20; i++) {
    const headerIp = i % 2 === 0 ? "::ffff:cb00:7105" : "203.0.113.5";
    const okRes = await invokeHandler(
      backend,
      makeRequest(
        {
          mahall_house_number: `H-HEX-${i}`,
          phone_number: `977772${String(i).padStart(4, "0")}`,
          password: "secretPassword",
        },
        { "cf-connecting-ip": headerIp },
      ),
    );
    assert.equal(okRes.status, 201);
  }
  const throttled = await invokeHandler(
    backend,
    makeRequest(
      {
        mahall_house_number: "H-HEX-21",
        phone_number: "9777729999",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "::FFFF:CB00:7105" },
    ),
  );
  assert.equal(throttled.status, 429);
});

Deno.test("14. Pre-auth Step 1 and Step 2 DB/RPC failures return JSON 500 with CORS headers and zero Auth users", async () => {
  // 14a: find_house_by_canonical_number RPC throws
  const backendRpcThrow = new InMemoryRegistrationBackend();
  backendRpcThrow.onFindHouseRpc = async () => {
    throw new Error("Internal connection string leak");
  };
  const rpcThrowRes = await invokeHandler(
    backendRpcThrow,
    makeRequest(
      {
        mahall_house_number: "H-ERR-1",
        phone_number: "9888811111",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.90" },
    ),
  );
  const rpcThrowPayload = await rpcThrowRes.json();
  assert.equal(rpcThrowRes.status, 500);
  assert.equal(rpcThrowRes.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(rpcThrowPayload.error, "Failed to verify Mahall house record");
  assert.equal(backendRpcThrow.operations[0].error_code, "house_lookup_failed");
  assert.equal(backendRpcThrow.createUserCalls, 0);

  // 14b: Step 1 house dependency count query returns DB error
  const backendDepErr = new InMemoryRegistrationBackend();
  backendDepErr.houses.push({
    id: backendDepErr.nextUuid(),
    mahall_house_number: "H-ERR-2",
    status: "unclaimed",
    phone_number: null,
  });
  backendDepErr.onPreAuthTableError = { table: "members", code: "57014" };
  const depErrRes = await invokeHandler(
    backendDepErr,
    makeRequest(
      {
        mahall_house_number: "H-ERR-2",
        phone_number: "9888822222",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.91" },
    ),
  );
  const depErrPayload = await depErrRes.json();
  assert.equal(depErrRes.status, 500);
  assert.equal(depErrRes.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(depErrPayload.error, "Failed to verify Mahall house record");
  assert.equal(backendDepErr.operations[0].error_code, "house_lookup_failed");
  assert.equal(backendDepErr.createUserCalls, 0);

  // 14c: Step 2 phone uniqueness check throws transport error
  const backendPhoneErr = new InMemoryRegistrationBackend();
  backendPhoneErr.onPreAuthTableError = {
    table: "user_phone_identities",
    thrown: true,
  };
  const phoneErrRes = await invokeHandler(
    backendPhoneErr,
    makeRequest(
      {
        mahall_house_number: "H-ERR-3",
        phone_number: "9888833333",
        password: "secretPassword",
      },
      { "cf-connecting-ip": "203.0.113.92" },
    ),
  );
  const phoneErrPayload = await phoneErrRes.json();
  assert.equal(phoneErrRes.status, 500);
  assert.equal(phoneErrRes.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    phoneErrPayload.error,
    "Failed to verify mobile number availability",
  );
  assert.equal(backendPhoneErr.operations[0].error_code, "phone_lookup_failed");
  assert.equal(backendPhoneErr.createUserCalls, 0);
});

Deno.test("rate-limiter RPC transport exception returns 500 with CORS and leaks no details", async () => {
  const backend = new InMemoryRegistrationBackend();
  backend.onRateLimitRpc = () => {
    throw new Error("ECONNRESET secret internal host db.internal:5432");
  };

  const res = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-401",
      phone_number: "9876543250",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backend.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.50" },
    },
  );

  const rawBody = await res.text();
  const payload = JSON.parse(rawBody);
  assert.equal(res.status, 500);
  assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payload.error,
    "Registration service temporarily unavailable. Please try again.",
  );
  assert.equal(rawBody.includes("ECONNRESET"), false);
  assert.equal(rawBody.includes("db.internal"), false);
  assert.equal(backend.createUserCalls, 0);
});

Deno.test("rate-limiter RPC error returns 500 with CORS and leaks no internal DB details", async () => {
  const backend = new InMemoryRegistrationBackend();
  backend.onRateLimitRpc = async () => ({
    data: null,
    error: { code: "XX000", message: "relation registration_rate_limits lock failure" },
  });

  const res = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-402",
      phone_number: "9876543251",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backend.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.51" },
    },
  );

  const rawBody = await res.text();
  const payload = JSON.parse(rawBody);
  assert.equal(res.status, 500);
  assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payload.error,
    "Registration service temporarily unavailable. Please try again.",
  );
  assert.equal(rawBody.includes("XX000"), false);
  assert.equal(rawBody.includes("registration_rate_limits"), false);
  assert.equal(backend.createUserCalls, 0);
});

Deno.test("auth_created confirmation failure triggers Auth compensation (success and delete failure -> pending_auth_cleanups)", async () => {
  // Case A: auth_created confirmation fails, Auth user deletion succeeds
  const backendOk = new InMemoryRegistrationBackend();
  let claimCallsOk = 0;
  backendOk.onOpsUpdate = (values, _opUuid, defaultFn) => {
    if (values.status === "auth_created") {
      return { data: null, error: { code: "XX000", message: "write unconfirmed" } };
    }
    return defaultFn();
  };
  backendOk.onOpsSelect = (_opUuid, _filters, defaultFn) => {
    const res = defaultFn();
    return res;
  };
  backendOk.onClaimRpc = async (_params, defaultFn) => {
    claimCallsOk += 1;
    return await defaultFn();
  };

  const resOk = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-403",
      phone_number: "9876543252",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendOk.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.52" },
    },
  );
  const payloadOk = await resOk.json();
  assert.equal(resOk.status, 500);
  assert.equal(resOk.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payloadOk.error,
    "Registration could not be completed. Please try again later.",
  );
  assert.equal(claimCallsOk, 0);
  assert.equal(backendOk.deleteUserCalls, 1);
  assert.equal(backendOk.operations[0].status, "failed");
  assert.equal(
    backendOk.operations[0].error_code,
    "auth_created_confirmation_failed",
  );
  assert.equal(backendOk.pendingAuthCleanups.length, 0);
  for (const user of backendOk.authUsers.values()) {
    assert.equal(user.deleted, true);
  }

  // Case B: auth_created confirmation fails AND deleteUser fails -> pending_auth_cleanups
  const backendDelFail = new InMemoryRegistrationBackend();
  let claimCallsDelFail = 0;
  backendDelFail.onOpsUpdate = (values, _opUuid, defaultFn) => {
    if (values.status === "auth_created") {
      return { data: null, error: { code: "XX000", message: "write failed" } };
    }
    return defaultFn();
  };
  backendDelFail.onDeleteUser = async () => ({
    error: { message: "Auth admin delete failed", status: 500 },
  });
  backendDelFail.onClaimRpc = async (_params, defaultFn) => {
    claimCallsDelFail += 1;
    return await defaultFn();
  };

  const resDelFail = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-404",
      phone_number: "9876543253",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendDelFail.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.53" },
    },
  );
  const payloadDelFail = await resDelFail.json();
  assert.equal(resDelFail.status, 500);
  assert.equal(resDelFail.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payloadDelFail.error,
    "Registration could not be completed. Please try again later.",
  );
  assert.equal(claimCallsDelFail, 0);
  assert.equal(backendDelFail.operations[0].status, "compensation_failed");
  assert.equal(
    backendDelFail.operations[0].error_code,
    "compensation_delete_failed",
  );
  assert.equal(backendDelFail.pendingAuthCleanups.length, 1);
  assert.equal(backendDelFail.pendingAuthCleanups[0].reason, "claim_compensation");
  assert.equal(backendDelFail.pendingAuthCleanups[0].status, "failed");
});

Deno.test("outer catch pre-claim exception compensates Auth user (success and delete failure -> pending_auth_cleanups)", async () => {
  // Case A: pre-claim exception after Auth creation, deleteUser succeeds
  const backendOk = new InMemoryRegistrationBackend();
  backendOk.onOpsUpdate = (values, _opUuid, defaultFn) => {
    if (values.status === "auth_created") {
      throw new Error("Simulated pre-claim crash");
    }
    return defaultFn();
  };

  const resOk = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-405",
      phone_number: "9876543254",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendOk.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.54" },
    },
  );
  const payloadOk = await resOk.json();
  assert.equal(resOk.status, 500);
  assert.equal(resOk.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(payloadOk.error, "An unexpected error occurred during registration");
  assert.equal(backendOk.deleteUserCalls, 1);
  assert.equal(backendOk.operations[0].status, "failed");
  assert.equal(backendOk.operations[0].error_code, "pre_claim_unhandled_error");
  assert.equal(backendOk.pendingAuthCleanups.length, 0);
  for (const user of backendOk.authUsers.values()) {
    assert.equal(user.deleted, true);
  }

  // Case B: pre-claim exception after Auth creation, deleteUser fails -> pending_auth_cleanups
  const backendDelFail = new InMemoryRegistrationBackend();
  backendDelFail.onOpsUpdate = (values, _opUuid, defaultFn) => {
    if (values.status === "auth_created") {
      throw new Error("Simulated pre-claim crash");
    }
    return defaultFn();
  };
  backendDelFail.onDeleteUser = async () => ({
    error: { message: "Auth service unavailable", status: 503 },
  });

  const resDelFail = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-406",
      phone_number: "9876543255",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendDelFail.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.55" },
    },
  );
  const payloadDelFail = await resDelFail.json();
  assert.equal(resDelFail.status, 500);
  assert.equal(resDelFail.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payloadDelFail.error,
    "An unexpected error occurred during registration",
  );
  assert.equal(backendDelFail.deleteUserCalls, 1);
  assert.equal(backendDelFail.operations[0].status, "compensation_failed");
  assert.equal(
    backendDelFail.operations[0].error_code,
    "compensation_delete_failed",
  );
  assert.equal(backendDelFail.pendingAuthCleanups.length, 1);
  assert.equal(backendDelFail.pendingAuthCleanups[0].reason, "claim_compensation");
  assert.equal(backendDelFail.pendingAuthCleanups[0].status, "failed");
  assert.equal(
    backendDelFail.pendingAuthCleanups[0].error_message,
    "Auth service unavailable",
  );
  for (const user of backendDelFail.authUsers.values()) {
    assert.notEqual(user.deleted, true);
  }
});

Deno.test("P0001 failure preserves Auth user when targetHouseErr occurs or user_phone_identities mapping exists", async () => {
  // Case A: P0001 claim error + targetHouseErr on verification read-back
  const backendHouseErr = new InMemoryRegistrationBackend();
  const houseA = {
    id: backendHouseErr.nextUuid(),
    mahall_house_number: "RM-407",
    status: "unclaimed",
    phone_number: null,
  };
  backendHouseErr.houses.push(houseA);

  let findHouseCallsA = 0;
  backendHouseErr.onFindHouseRpc = async () => {
    findHouseCallsA += 1;
    if (findHouseCallsA === 1) {
      return { data: [houseA], error: null };
    }
    return { data: null, error: { code: "XX000", message: "house lookup failed" } };
  };
  backendHouseErr.onClaimRpc = async () => ({
    data: null,
    error: { code: "P0001", message: "claim conflict" },
  });

  const resHouseErr = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-407",
      phone_number: "9876543256",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendHouseErr.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.56" },
    },
  );
  const payloadHouseErr = await resHouseErr.json();
  assert.equal(resHouseErr.status, 500);
  assert.equal(resHouseErr.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payloadHouseErr.error,
    "Registration status could not be confirmed. Please try signing in, or contact the Mahall Committee office.",
  );
  assert.equal(backendHouseErr.deleteUserCalls, 0);
  assert.equal(backendHouseErr.pendingAuthCleanups.length, 0);
  for (const user of backendHouseErr.authUsers.values()) {
    assert.notEqual(user.deleted, true);
  }

  // Case B: P0001 claim error + user_phone_identities mapping already created for createdUserId
  const backendIdentityMapped = new InMemoryRegistrationBackend();
  const houseB = {
    id: backendIdentityMapped.nextUuid(),
    mahall_house_number: "RM-408",
    status: "unclaimed",
    phone_number: null,
  };
  backendIdentityMapped.houses.push(houseB);
  backendIdentityMapped.onClaimRpc = async (params) => {
    // Simulate partial/committed phone identity mapping despite ambiguous/P0001 failure response
    backendIdentityMapped.userPhoneIdentities.set(
      String(params.p_phone_number),
      String(params.p_auth_user_id),
    );
    return {
      data: null,
      error: { code: "P0001", message: "partial failure after identity mapping" },
    };
  };

  const resIdentityMapped = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-408",
      phone_number: "9876543257",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendIdentityMapped.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.57" },
    },
  );
  const payloadIdentityMapped = await resIdentityMapped.json();
  assert.equal(resIdentityMapped.status, 500);
  assert.equal(resIdentityMapped.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(
    payloadIdentityMapped.error,
    "Registration status could not be confirmed. Please try signing in, or contact the Mahall Committee office.",
  );
  assert.equal(backendIdentityMapped.deleteUserCalls, 0);
  assert.equal(backendIdentityMapped.pendingAuthCleanups.length, 0);
  for (const user of backendIdentityMapped.authUsers.values()) {
    assert.notEqual(user.deleted, true);
  }
});

Deno.test("pre-auth eligibility rejects houses with members, household_users, rejected, or pending state", async () => {
  const expectedMsg =
    "Unable to register this Mahall House Number online. If this is your house, please contact the Mahall Committee office.";

  // 1. Existing members row on unclaimed house
  const backendMembers = new InMemoryRegistrationBackend();
  const hMembers = {
    id: backendMembers.nextUuid(),
    mahall_house_number: "RM-409",
    status: "unclaimed",
    phone_number: null,
  };
  backendMembers.houses.push(hMembers);
  backendMembers.memberHouseIds.add(hMembers.id);

  const resMembers = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-409",
      phone_number: "9876543258",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendMembers.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.58" },
    },
  );
  assert.equal(resMembers.status, 400);
  assert.equal(resMembers.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal((await resMembers.json()).error, expectedMsg);
  assert.equal(backendMembers.operations[0].error_code, "house_ineligible");
  assert.equal(backendMembers.createUserCalls, 0);

  // 2. Existing household_users row on unclaimed house
  const backendUsers = new InMemoryRegistrationBackend();
  const hUsers = {
    id: backendUsers.nextUuid(),
    mahall_house_number: "RM-410",
    status: "unclaimed",
    phone_number: null,
  };
  backendUsers.houses.push(hUsers);
  backendUsers.householdUsers.push({
    user_id: backendUsers.nextUuid(),
    house_id: hUsers.id,
  });

  const resUsers = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-410",
      phone_number: "9876543259",
      password: "Password123!",
    }),
    {
      createAdminClient: () => backendUsers.createClient(),
      remoteAddr: { transport: "tcp", hostname: "203.0.113.59" },
    },
  );
  assert.equal(resUsers.status, 400);
  assert.equal(resUsers.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal((await resUsers.json()).error, expectedMsg);
  assert.equal(backendUsers.operations[0].error_code, "house_ineligible");
  assert.equal(backendUsers.createUserCalls, 0);

  // 3 & 4. Non-unclaimed statuses ("rejected" and "pending") with null phone_number
  for (const [idx, status] of (["rejected", "pending"] as const).entries()) {
    const backendState = new InMemoryRegistrationBackend();
    backendState.houses.push({
      id: backendState.nextUuid(),
      mahall_house_number: `RM-41${1 + idx}`,
      status,
      phone_number: null,
    });

    const resState = await handleRegistrationRequest(
      makeRequest({
        mahall_house_number: `RM-41${1 + idx}`,
        phone_number: `987654326${idx}`,
        password: "Password123!",
      }),
      {
        createAdminClient: () => backendState.createClient(),
        remoteAddr: {
          transport: "tcp",
          hostname: `203.0.113.${60 + idx}`,
        },
      },
    );
    assert.equal(resState.status, 400);
    assert.equal(resState.headers.get("Access-Control-Allow-Origin"), "*");
    assert.equal((await resState.json()).error, expectedMsg);
    assert.equal(backendState.operations[0].error_code, "house_ineligible");
    assert.equal(backendState.createUserCalls, 0);
  }
});

Deno.test("missing env vars configuration error (matching index.ts) returns 500 with CORS and no secret leakage", async () => {
  const res = await handleRegistrationRequest(
    makeRequest({
      mahall_house_number: "RM-413",
      phone_number: "9876543262",
      password: "Password123!",
    }),
    {
      remoteAddr: { transport: "tcp", hostname: "203.0.113.62" },
      createAdminClient: () => {
        throw new Error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
      },
    },
  );

  const rawBody = await res.text();
  const payload = JSON.parse(rawBody);
  assert.equal(res.status, 500);
  assert.equal(res.headers.get("Access-Control-Allow-Origin"), "*");
  assert.equal(payload.error, "Server configuration error");
  assert.equal(rawBody.includes("SUPABASE_SERVICE_ROLE_KEY"), false);
});
