// register-household/handler.ts
// Core request handler and security helpers for public household self-registration.

export interface AuthUserRecord {
  id: string;
  email?: string;
  user_metadata?: Record<string, unknown>;
}

export interface AuthErrorLike {
  message?: string;
  status?: number;
  code?: string;
}

export interface DbErrorLike {
  code?: string;
  message?: string;
}

export interface QueryResultLike<T = unknown> {
  data?: T | null;
  error: DbErrorLike | null;
  count?: number | null;
}

export interface SelectChainLike extends PromiseLike<QueryResultLike> {
  eq(column: string, value: unknown): SelectChainLike;
  maybeSingle<T = Record<string, unknown>>(): PromiseLike<QueryResultLike<T>>;
}

export interface UpdateChainLike extends PromiseLike<QueryResultLike> {
  eq(column: string, value: unknown): UpdateChainLike;
  select(columns?: string): SelectChainLike;
}

export interface TableQueryBuilderLike {
  select(
    columns?: string,
    options?: { count?: "exact" | "planned" | "estimated"; head?: boolean },
  ): SelectChainLike;
  update(values: Record<string, unknown>): UpdateChainLike;
  insert(
    values: Record<string, unknown> | Record<string, unknown>[],
  ): PromiseLike<QueryResultLike>;
}

export interface RegistrationAdminClient {
  rpc(
    fn: string,
    params?: Record<string, unknown>,
  ): Promise<QueryResultLike<unknown>>;
  from(table: string): TableQueryBuilderLike;
  auth: {
    admin: {
      createUser(attributes: {
        email: string;
        password: string;
        email_confirm?: boolean;
        user_metadata?: Record<string, unknown>;
      }): Promise<{
        data: { user: AuthUserRecord | null } | null;
        error: AuthErrorLike | null;
      }>;
      getUserById(uid: string): Promise<{
        data: { user: AuthUserRecord | null } | null;
        error: AuthErrorLike | null;
      }>;
      deleteUser(uid: string): Promise<{
        data?: unknown;
        error: AuthErrorLike | null;
      }>;
    };
  };
}

export interface RemoteAddrLike {
  transport: string;
  hostname?: string;
}

export interface RegistrationHandlerDeps {
  createAdminClient: () => RegistrationAdminClient;
  remoteAddr?: RemoteAddrLike | null;
}

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const IPV4_REGEX =
  /^(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const HOUSEHOLD_ACCOUNT_DOMAIN = "accounts.ramapuram-mahall.local";

function corsOk(): Response {
  return new Response(null, { status: 204, headers: CORS_HEADERS });
}

function jsonOk(
  body: unknown,
  status = 200,
  additionalHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

function jsonErr(
  message: string,
  status = 400,
  additionalHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

export function normalisePhone(raw: string): string | null {
  const digits = raw.replace(/\D/g, "");
  if (digits.length === 10) return digits;
  if (digits.length === 11 && digits.startsWith("0")) return digits.slice(1);
  if (digits.length === 12 && digits.startsWith("91")) return digits.slice(2);
  if (digits.length === 13 && digits.startsWith("091")) return digits.slice(3);
  return null;
}

export function normalizeHouseNumber(raw: unknown): string {
  return typeof raw === "string" ? raw.trim().toUpperCase() : "";
}

/**
 * Validates and canonicalizes a single IPv4 or IPv6 host address.
 * Unwraps IPv4-mapped IPv6 addresses (`::ffff:...`) to canonical dotted-quad IPv4
 * and rejects multi-value strings, CIDR prefixes, ports, or zone identifiers.
 */
export function normalizeTrustedIp(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const candidate = raw.trim();
  if (!candidate || candidate.length > 45) return null;
  if (/[\s,/%]/.test(candidate)) return null;

  if (IPV4_REGEX.test(candidate)) {
    return candidate;
  }

  if (!candidate.includes(":")) {
    return null;
  }

  let parsedHost: string;
  try {
    const parsedUrl = new URL(`http://[${candidate}]`);
    parsedHost = parsedUrl.hostname.toLowerCase();
  } catch {
    return null;
  }

  if (!parsedHost.startsWith("[") || !parsedHost.endsWith("]")) {
    return null;
  }

  const ipv6 = parsedHost.slice(1, -1);
  if (ipv6.startsWith("::ffff:")) {
    const tail = ipv6.slice("::ffff:".length);
    if (IPV4_REGEX.test(tail)) {
      return tail;
    }
    const hexMatch = /^([0-9a-f]{1,4}):([0-9a-f]{1,4})$/.exec(tail);
    if (hexMatch) {
      const high = parseInt(hexMatch[1], 16);
      const low = parseInt(hexMatch[2], 16);
      return `${(high >> 8) & 0xff}.${high & 0xff}.${(low >> 8) & 0xff}.${low & 0xff}`;
    }
  }

  return ipv6;
}

/**
 * Resolves the caller's IP address exclusively from trusted gateway signals:
 *  1. Cloudflare's gateway-overwritten `cf-connecting-ip` header (fail-closed if malformed).
 *  2. Unforgeable TCP socket peer `remoteAddr` when no gateway header is present.
 * Explicitly ignores spoofable client headers (`x-forwarded-for`, `x-real-ip`, etc.).
 */
export function extractTrustedClientIp(
  req: Request,
  remoteAddr?: RemoteAddrLike | null,
): string | null {
  const cfConnectingIp = req.headers.get("cf-connecting-ip");
  if (cfConnectingIp !== null) {
    return normalizeTrustedIp(cfConnectingIp);
  }

  if (remoteAddr?.transport === "tcp" && typeof remoteAddr.hostname === "string") {
    return normalizeTrustedIp(remoteAddr.hostname);
  }

  return null;
}

interface CanonicalHouseRecord {
  id: string;
  mahall_house_number: string;
  status: string;
  phone_number: string | null;
}

function parseCanonicalHouseRecord(data: unknown): CanonicalHouseRecord | null {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return null;
  }
  const row = data as Record<string, unknown>;
  if (
    typeof row.id !== "string" ||
    typeof row.mahall_house_number !== "string" ||
    typeof row.status !== "string"
  ) {
    return null;
  }
  return {
    id: row.id,
    mahall_house_number: row.mahall_house_number,
    status: row.status,
    phone_number:
      typeof row.phone_number === "string" ? row.phone_number : null,
  };
}

interface RecoveryRpcPayload {
  outcome: "matched_operation" | "duplicate_identity" | "not_found" | string;
  auth_user_id: string | null;
  matches_operation: boolean;
}

function parseRecoveryPayload(data: unknown): RecoveryRpcPayload | null {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return null;
  }
  const row = data as Record<string, unknown>;
  if (typeof row.outcome !== "string") {
    return null;
  }
  return {
    outcome: row.outcome,
    auth_user_id:
      typeof row.auth_user_id === "string" ? row.auth_user_id : null,
    matches_operation: row.matches_operation === true,
  };
}

interface RateLimitRpcPayload {
  allowed: boolean;
  reason?: string;
  operation_uuid?: string;
}

function parseRateLimitPayload(data: unknown): RateLimitRpcPayload | null {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return null;
  }
  const row = data as Record<string, unknown>;
  if (typeof row.allowed !== "boolean") {
    return null;
  }
  return {
    allowed: row.allowed,
    reason: typeof row.reason === "string" ? row.reason : undefined,
    operation_uuid:
      typeof row.operation_uuid === "string" ? row.operation_uuid : undefined,
  };
}

export async function handleRegistrationRequest(
  req: Request,
  deps: RegistrationHandlerDeps,
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return corsOk();
  }

  if (req.method !== "POST") {
    return jsonErr("Method not allowed", 405);
  }

  let adminClient: RegistrationAdminClient;
  try {
    adminClient = deps.createAdminClient();
  } catch (err) {
    console.error(
      "register-household: failed to initialize admin client",
      err instanceof Error ? err.name : "ConfigError",
    );
    return jsonErr("Server configuration error", 500);
  }

  let body: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > 8192) {
      return jsonErr("Request payload exceeds maximum permitted size", 413);
    }
    const parsed: unknown = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonErr("Invalid JSON payload", 400);
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonErr("Invalid JSON payload", 400);
  }

  const canonicalHouseNumber = normalizeHouseNumber(body.mahall_house_number);
  const rawPhone =
    typeof body.phone_number === "string" ? body.phone_number.trim() : "";
  const rawPassword =
    typeof body.password === "string" ? body.password : "";
  const rawConfirmPassword =
    typeof body.confirm_password === "string" ? body.confirm_password : "";

  if (!canonicalHouseNumber) {
    return jsonErr("Mahall house number is required", 400);
  }
  if (canonicalHouseNumber.length > 20) {
    return jsonErr("Invalid Mahall house number format", 400);
  }
  if (!rawPhone) {
    return jsonErr("Login mobile number is required", 400);
  }
  if (!rawPassword) {
    return jsonErr("Password is required", 400);
  }

  if (rawPassword.length < 6 || rawPassword.length > 72) {
    return jsonErr("Password must be between 6 and 72 characters long", 400);
  }
  if (rawConfirmPassword && rawPassword !== rawConfirmPassword) {
    return jsonErr("Passwords do not match", 400);
  }

  const phone = normalisePhone(rawPhone);
  if (!phone || !/^[6-9]\d{9}$/.test(phone)) {
    return jsonErr(
      "Invalid login mobile number. Provide a valid 10-digit Indian mobile number.",
      400,
    );
  }

  const trustedClientIp = extractTrustedClientIp(req, deps.remoteAddr);
  if (!trustedClientIp) {
    return jsonErr(
      "Registration service temporarily unavailable. Please try again.",
      503,
    );
  }

  // --- Concurrency-Safe Database-Side Rate Limiter (IP + Phone + Canonical House) ---
  let rateLimitRaw: unknown = null;
  let rateLimitErr: { code?: string; message?: string } | null = null;
  try {
    const rpcRes = await adminClient.rpc(
      "check_and_record_registration_attempt",
      {
        p_phone_number: phone,
        p_mahall_house_number: canonicalHouseNumber,
        p_ip_address: trustedClientIp,
        p_window_minutes: 15,
        p_max_phone_attempts: 5,
        p_max_house_attempts: 5,
        p_max_ip_attempts: 20,
      },
    );
    rateLimitRaw = rpcRes.data;
    rateLimitErr = rpcRes.error;
  } catch (rateLimitEx) {
    console.error(
      "register-household: rate limit check threw",
      rateLimitEx instanceof Error ? rateLimitEx.name : "UnknownError",
    );
    return jsonErr(
      "Registration service temporarily unavailable. Please try again.",
      500,
    );
  }

  const rateLimitResult = parseRateLimitPayload(rateLimitRaw);
  if (rateLimitErr || !rateLimitResult) {
    console.error(
      "register-household: rate limit check failed",
      rateLimitErr?.code ?? "invalid_response",
    );
    return jsonErr(
      "Registration service temporarily unavailable. Please try again.",
      500,
    );
  }

  if (!rateLimitResult.allowed) {
    if (rateLimitResult.reason === "invalid_client_ip") {
      return jsonErr(
        "Registration service temporarily unavailable. Please try again.",
        503,
      );
    }
    if (
      rateLimitResult.reason === "invalid_input" ||
      rateLimitResult.reason === "invalid_phone_format"
    ) {
      return jsonErr("Invalid registration details provided.", 400);
    }
    return jsonErr(
      "Too many registration attempts. Please wait 15 minutes before trying again.",
      429,
      { "Retry-After": "900" },
    );
  }

  const operationUuid = rateLimitResult.operation_uuid;
  if (!operationUuid || !UUID_REGEX.test(operationUuid)) {
    console.error("register-household: missing valid operation_uuid from rate limiter");
    return jsonErr(
      "Registration service temporarily unavailable. Please try again.",
      500,
    );
  }

  const markPreAuthOperationFailed = async (code: string): Promise<void> => {
    try {
      await adminClient
        .from("household_registration_operations")
        .update({
          status: "failed",
          error_code: code,
          updated_at: new Date().toISOString(),
        })
        .eq("operation_uuid", operationUuid);
    } catch {
      // Best-effort audit status update; fail closed below regardless
    }
  };

  // --- 1. Canonical house lookup matching idx_houses_canonical_house_number ---
  let house: CanonicalHouseRecord | null = null;
  let hasExistingData = false;
  try {
    const { data: houseRaw, error: houseErr } = await adminClient.rpc(
      "find_house_by_canonical_number",
      { p_mahall_house_number: canonicalHouseNumber },
    );

    if (houseErr) {
      console.error(
        "register-household: canonical house lookup failed",
        houseErr.code ?? "rpc_error",
      );
      await markPreAuthOperationFailed("house_lookup_failed");
      return jsonErr("Failed to verify Mahall house record", 500);
    }

    house = parseCanonicalHouseRecord(houseRaw);
    if (house) {
      const [
        { count: detailsCount, error: detailsErr },
        { count: membersCount, error: membersErr },
        { count: usersCount, error: usersErr },
      ] = await Promise.all([
        adminClient
          .from("house_details")
          .select("id", { count: "exact", head: true })
          .eq("house_id", house.id),
        adminClient
          .from("members")
          .select("id", { count: "exact", head: true })
          .eq("house_id", house.id),
        adminClient
          .from("household_users")
          .select("id", { count: "exact", head: true })
          .eq("house_id", house.id),
      ]);

      if (detailsErr || membersErr || usersErr) {
        console.error(
          "register-household: house dependency lookup failed",
          detailsErr?.code ?? membersErr?.code ?? usersErr?.code ?? "db_error",
        );
        await markPreAuthOperationFailed("house_lookup_failed");
        return jsonErr("Failed to verify Mahall house record", 500);
      }

      hasExistingData =
        (detailsCount ?? 0) > 0 || (membersCount ?? 0) > 0 || (usersCount ?? 0) > 0;
    }
  } catch (houseEx) {
    console.error(
      "register-household: house lookup threw exception",
      houseEx instanceof Error ? houseEx.name : "UnknownError",
    );
    await markPreAuthOperationFailed("house_lookup_failed");
    return jsonErr("Failed to verify Mahall house record", 500);
  }

  const isHouseIneligible =
    house !== null &&
    (house.status !== "unclaimed" ||
      Boolean(house.phone_number) ||
      hasExistingData);

  if (isHouseIneligible) {
    await markPreAuthOperationFailed("house_ineligible");

    // ANTI-ENUMERATION: Generic unified response for all ineligible houses
    return jsonErr(
      "Unable to register this Mahall House Number online. If this is your house, please contact the Mahall Committee office.",
      400,
    );
  }

  // --- 2. Enforce global phone uniqueness across all account identities ---
  let existingIdentity: Record<string, unknown> | null = null;
  let existingHouseWithPhone: Record<string, unknown> | null = null;
  try {
    const [identityRes, housePhoneRes] = await Promise.all([
      adminClient
        .from("user_phone_identities")
        .select("user_id")
        .eq("phone_number", phone)
        .maybeSingle(),
      adminClient
        .from("houses")
        .select("id")
        .eq("phone_number", phone)
        .maybeSingle(),
    ]);

    if (identityRes.error || housePhoneRes.error) {
      console.error(
        "register-household: phone uniqueness lookup failed",
        identityRes.error?.code ?? housePhoneRes.error?.code ?? "db_error",
      );
      await markPreAuthOperationFailed("phone_lookup_failed");
      return jsonErr("Failed to verify mobile number availability", 500);
    }

    existingIdentity =
      identityRes.data && typeof identityRes.data === "object"
        ? (identityRes.data as Record<string, unknown>)
        : null;
    existingHouseWithPhone =
      housePhoneRes.data && typeof housePhoneRes.data === "object"
        ? (housePhoneRes.data as Record<string, unknown>)
        : null;
  } catch (phoneEx) {
    console.error(
      "register-household: phone uniqueness lookup threw exception",
      phoneEx instanceof Error ? phoneEx.name : "UnknownError",
    );
    await markPreAuthOperationFailed("phone_lookup_failed");
    return jsonErr("Failed to verify mobile number availability", 500);
  }

  if (existingIdentity || existingHouseWithPhone) {
    await markPreAuthOperationFailed("phone_ineligible");

    // ANTI-ENUMERATION: Generic response for already registered mobile numbers
    return jsonErr(
      "Unable to register with this mobile number. If you already have an account, please sign in, or contact the Mahall Committee office.",
      400,
    );
  }

  // --- 3. Create Canonical Supabase Auth user with O(1) indexed recovery ---
  const canonicalEmail = `${phone}@${HOUSEHOLD_ACCOUNT_DOMAIN}`;
  let createdUserId: string | null = null;
  let claimRpcStarted = false;

  try {
    let authCreationError: AuthErrorLike | null = null;
    let createdUser: AuthUserRecord | null = null;

    try {
      const { data: authData, error: authErr } =
        await adminClient.auth.admin.createUser({
          email: canonicalEmail,
          password: rawPassword,
          email_confirm: true,
          user_metadata: {
            phone_number: phone,
            mahall_house_number: canonicalHouseNumber,
            phone_verified: false,
            claim_type: "public_unverified",
            verification_status: "pending_committee",
            registration_operation_uuid: operationUuid,
          },
        });

      if (authErr || !authData?.user) {
        if (authErr) {
          authCreationError = {
            message: authErr.message,
            status: authErr.status,
            code: authErr.code,
          };
        }
      } else {
        createdUser = authData.user;
      }
    } catch (authThrown) {
      authCreationError = {
        message:
          authThrown instanceof Error ? authThrown.message : String(authThrown),
      };
    }

    if (!createdUser) {
      console.warn(
        "register-household: auth.createUser unconfirmed, performing O(1) recovery lookup:",
        authCreationError?.code ?? "unconfirmed",
      );

      let recoveryPayload: RecoveryRpcPayload | null = null;
      let recoveryLookupErrored = false;

      try {
        const { data: recoveryRaw, error: recoveryErr } = await adminClient.rpc(
          "lookup_auth_user_for_registration_recovery",
          {
            p_operation_uuid: operationUuid,
            p_phone_number: phone,
            p_canonical_email: canonicalEmail,
          },
        );
        if (recoveryErr) {
          recoveryLookupErrored = true;
          console.error(
            "register-household: recovery lookup RPC failed:",
            recoveryErr.code ?? "rpc_error",
          );
        } else {
          recoveryPayload = parseRecoveryPayload(recoveryRaw);
          if (!recoveryPayload) {
            recoveryLookupErrored = true;
            console.error("register-household: malformed recovery lookup response");
          }
        }
      } catch (recoveryThrown) {
        recoveryLookupErrored = true;
        console.error(
          "register-household: recovery lookup threw exception:",
          recoveryThrown instanceof Error ? recoveryThrown.name : "UnknownError",
        );
      }

      if (
        recoveryPayload?.outcome === "matched_operation" &&
        recoveryPayload.matches_operation &&
        recoveryPayload.auth_user_id &&
        UUID_REGEX.test(recoveryPayload.auth_user_id)
      ) {
        try {
          const { data: verifiedData, error: verifiedErr } =
            await adminClient.auth.admin.getUserById(recoveryPayload.auth_user_id);

          const verifiedUser = verifiedData?.user ?? null;
          if (
            !verifiedErr &&
            verifiedUser &&
            verifiedUser.email?.toLowerCase() === canonicalEmail.toLowerCase() &&
            verifiedUser.user_metadata?.registration_operation_uuid === operationUuid
          ) {
            console.info(
              `register-household: recovered matching Auth user ${verifiedUser.id} for operation ${operationUuid}`,
            );
            createdUser = verifiedUser;
          } else {
            console.error(
              `register-household: Auth user ${recoveryPayload.auth_user_id} could not be confirmed via getUserById for operation ${operationUuid}:`,
              verifiedErr?.code ?? "metadata_mismatch",
            );
          }
        } catch (getUserThrown) {
          console.error(
            `register-household: getUserById threw during recovery for operation ${operationUuid}:`,
            getUserThrown instanceof Error ? getUserThrown.name : "UnknownError",
          );
        }
      }

      if (!createdUser) {
        const isDuplicateAuthCode =
          authCreationError?.code === "email_exists" ||
          authCreationError?.code === "user_already_exists";

        const isConfirmedDuplicate =
          recoveryPayload?.outcome === "duplicate_identity" ||
          (recoveryPayload?.outcome !== "matched_operation" &&
            isDuplicateAuthCode);

        const isConfirmedNotFound =
          !recoveryLookupErrored &&
          recoveryPayload?.outcome === "not_found" &&
          !isDuplicateAuthCode;

        const errorCode = isConfirmedDuplicate
          ? "phone_already_registered"
          : isConfirmedNotFound
            ? "auth_creation_failed"
            : "auth_creation_unconfirmed";

        try {
          const { error: opUpdateErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "failed",
              error_code: errorCode,
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (opUpdateErr) {
            console.error(
              `register-household: failed to update operation to ${errorCode}:`,
              opUpdateErr.code ?? "db_error",
            );
          }
        } catch (opUpdateThrown) {
          console.error(
            `register-household: exception updating operation to ${errorCode}:`,
            opUpdateThrown instanceof Error ? opUpdateThrown.name : "UnknownError",
          );
        }

        if (isConfirmedDuplicate) {
          return jsonErr(
            "Unable to register with this mobile number. If you already have an account, please sign in, or contact the Mahall Committee office.",
            400,
          );
        }

        return jsonErr(
          "Registration could not be completed. Please try again later.",
          500,
        );
      }
    }

    createdUserId = createdUser.id;

    // Update operation status to auth_created and capture response
    const { data: updateDataRaw, error: updateErr } = await adminClient
      .from("household_registration_operations")
      .update({
        auth_user_id: createdUserId,
        status: "auth_created",
        updated_at: new Date().toISOString(),
      })
      .eq("operation_uuid", operationUuid)
      .select("operation_uuid, status, auth_user_id")
      .maybeSingle();

    const updateData =
      updateDataRaw && typeof updateDataRaw === "object"
        ? (updateDataRaw as Record<string, unknown>)
        : null;

    let authCreatedConfirmed = false;

    if (
      !updateErr &&
      updateData &&
      updateData.operation_uuid === operationUuid &&
      updateData.status === "auth_created" &&
      updateData.auth_user_id === createdUserId
    ) {
      authCreatedConfirmed = true;
    } else {
      console.warn(
        "register-household: operation update response uncertain, performing read-back",
        updateErr?.code ?? "unconfirmed",
      );

      const { data: readBackRaw, error: readBackErr } = await adminClient
        .from("household_registration_operations")
        .select("operation_uuid, status, auth_user_id")
        .eq("operation_uuid", operationUuid)
        .maybeSingle();

      const readBack =
        readBackRaw && typeof readBackRaw === "object"
          ? (readBackRaw as Record<string, unknown>)
          : null;

      if (
        !readBackErr &&
        readBack &&
        readBack.operation_uuid === operationUuid &&
        readBack.status === "auth_created" &&
        readBack.auth_user_id === createdUserId
      ) {
        authCreatedConfirmed = true;
      }
    }

    if (!authCreatedConfirmed) {
      console.error(
        `register-household: failed to confirm auth_created state for operation ${operationUuid}. Aborting before claim RPC.`,
      );
      let delAuthErrorMessage: string | null = null;
      try {
        const { error: delAuthErr } =
          await adminClient.auth.admin.deleteUser(createdUserId);
        if (delAuthErr) {
          delAuthErrorMessage =
            delAuthErr.message || "Auth user deletion rejected";
        }
      } catch (delThrown) {
        delAuthErrorMessage =
          delThrown instanceof Error ? delThrown.message : String(delThrown);
      }

      if (delAuthErrorMessage !== null) {
        console.error(
          `COMPENSATION ALERT: Failed to delete Auth user ${createdUserId} after unconfirmed operation status`,
        );

        try {
          const { error: updateOpErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "compensation_failed",
              error_code: "compensation_delete_failed",
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (updateOpErr) {
            console.error(
              "Failed to update operation to compensation_failed:",
              updateOpErr.code ?? "db_error",
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to compensation_failed:",
            updateThrown instanceof Error ? updateThrown.name : "UnknownError",
          );
        }

        try {
          const { error: cleanupInsertErr } = await adminClient
            .from("pending_auth_cleanups")
            .insert({
              auth_user_id: createdUserId,
              reason: "claim_compensation",
              status: "failed",
              error_message: delAuthErrorMessage,
              attempts: 1,
              last_attempt_at: new Date().toISOString(),
            });

          if (cleanupInsertErr) {
            console.error(
              `CRITICAL: Failed to record pending auth cleanup for user ${createdUserId}:`,
              cleanupInsertErr.code ?? "db_error",
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL: Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown instanceof Error ? cleanupThrown.name : "UnknownError",
          );
        }
      } else {
        try {
          const { error: updateOpErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "failed",
              error_code: "auth_created_confirmation_failed",
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (updateOpErr) {
            console.error(
              "Failed to update operation to failed:",
              updateOpErr.code ?? "db_error",
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to failed:",
            updateThrown instanceof Error ? updateThrown.name : "UnknownError",
          );
        }
      }

      return jsonErr(
        "Registration could not be completed. Please try again later.",
        500,
      );
    }

    // --- 4. Invoke atomic claim RPC with canonically normalized house number ---
    claimRpcStarted = true;
    let rpcResult: Record<string, unknown> | null = null;
    let rpcErr: DbErrorLike | null = null;
    let rpcThrown = false;

    try {
      const res = await adminClient.rpc("claim_household_for_user", {
        p_operation_uuid: operationUuid,
        p_auth_user_id: createdUserId,
        p_phone_number: phone,
        p_mahall_house_number: canonicalHouseNumber,
      });
      rpcResult =
        res.data && typeof res.data === "object" && !Array.isArray(res.data)
          ? (res.data as Record<string, unknown>)
          : null;
      rpcErr = res.error;
    } catch (rpcEx) {
      rpcThrown = true;
      console.error(
        "register-household: claim RPC threw transport/network exception:",
        rpcEx instanceof Error ? rpcEx.name : "UnknownError",
      );
    }

    if (!rpcThrown && !rpcErr && rpcResult?.success === true && rpcResult?.house_id) {
      const claimedHouseNumber =
        typeof rpcResult.mahall_house_number === "string"
          ? rpcResult.mahall_house_number
          : canonicalHouseNumber;
      return jsonOk(
        {
          success: true,
          message:
            "Registration successful! Your household account is ready. Changes autosave automatically, and your household moves to Pending review automatically once all required details and family members are entered.",
          house_id: rpcResult.house_id,
          mahall_house_number: claimedHouseNumber,
          status: "draft",
        },
        201,
      );
    }

    console.error(
      "register-household: claim RPC returned error/status, verifying database state",
      rpcErr?.code || (rpcThrown ? "rpc_exception" : "claim_rpc_unconfirmed"),
    );

    // Verify actual database state using canonical house lookup matching idx_houses_canonical_house_number
    const [opCheckRes, userMappingRes, phoneIdentityMappingRes, targetHouseRes] =
      await Promise.all([
        adminClient
          .from("household_registration_operations")
          .select("status, house_id")
          .eq("operation_uuid", operationUuid)
          .maybeSingle(),
        adminClient
          .from("household_users")
          .select("house_id")
          .eq("user_id", createdUserId)
          .maybeSingle(),
        adminClient
          .from("user_phone_identities")
          .select("user_id")
          .eq("user_id", createdUserId)
          .maybeSingle(),
        adminClient.rpc("find_house_by_canonical_number", {
          p_mahall_house_number: canonicalHouseNumber,
        }),
      ]);

    const { data: opCheckRaw, error: opCheckErr } = opCheckRes;
    const { data: userMapping, error: userMappingErr } = userMappingRes;
    const { data: phoneIdentityMapping, error: phoneIdentityMappingErr } =
      phoneIdentityMappingRes;
    const { data: targetHouseRaw, error: targetHouseErr } = targetHouseRes;

    const opCheck =
      opCheckRaw && typeof opCheckRaw === "object"
        ? (opCheckRaw as Record<string, unknown>)
        : null;
    const targetHouseCheck = parseCanonicalHouseRecord(targetHouseRaw);

    // 1. Preserve existing completed-state read-back behavior
    if (!opCheckErr && opCheck?.status === "completed" && opCheck?.house_id) {
      return jsonOk(
        {
          success: true,
          message:
            "Registration successful! Your household account is ready. Changes autosave automatically, and your household moves to Pending review automatically once all required details and family members are entered.",
          house_id: opCheck.house_id,
          mahall_house_number:
            targetHouseCheck?.mahall_house_number ?? canonicalHouseNumber,
          status: "draft",
        },
        201,
      );
    }

    // 2. Definitive database failure verification before compensating Auth user
    const isDefinitiveDbError =
      !rpcThrown &&
      Boolean(
        rpcErr &&
          typeof rpcErr.code === "string" &&
          /^[0-9A-Z]{5}$/.test(rpcErr.code) &&
          !rpcErr.code.startsWith("08") &&
          rpcErr.code !== "40003",
      );

    // Any absent, unclaimed, archived (phone_number === null), or differently owned house
    // confirms this caller's phone did not claim it.
    const isTargetHouseNotOwnedByCallerPhone =
      !targetHouseErr &&
      (targetHouseCheck === null ||
        targetHouseCheck.phone_number === null ||
        targetHouseCheck.phone_number !== phone);

    const isConfirmedUnclaimedFailure =
      isDefinitiveDbError &&
      !opCheckErr &&
      opCheck?.status === "auth_created" &&
      !opCheck.house_id &&
      !userMappingErr &&
      userMapping === null &&
      !phoneIdentityMappingErr &&
      phoneIdentityMapping === null &&
      isTargetHouseNotOwnedByCallerPhone;

    if (isConfirmedUnclaimedFailure) {
      console.warn(
        `register-household: definitive claim failure confirmed for operation ${operationUuid}. Compensating Auth user ${createdUserId}.`,
      );

      let delAuthErrorMessage: string | null = null;
      try {
        const { error: delAuthErr } =
          await adminClient.auth.admin.deleteUser(createdUserId);
        if (delAuthErr) {
          delAuthErrorMessage =
            delAuthErr.message || "Auth user deletion rejected";
        }
      } catch (delThrown) {
        delAuthErrorMessage =
          delThrown instanceof Error ? delThrown.message : String(delThrown);
      }

      if (delAuthErrorMessage !== null) {
        console.error(
          `COMPENSATION ALERT: Failed to delete Auth user ${createdUserId} after confirmed claim failure`,
        );

        try {
          const { error: updateOpErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "compensation_failed",
              error_code: "compensation_delete_failed",
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (updateOpErr) {
            console.error(
              "register-household: failed to update operation to compensation_failed:",
              updateOpErr.code ?? "db_error",
            );
          }
        } catch (updateThrown) {
          console.error(
            "register-household: exception updating operation to compensation_failed:",
            updateThrown instanceof Error ? updateThrown.name : "UnknownError",
          );
        }

        try {
          const { error: cleanupInsertErr } = await adminClient
            .from("pending_auth_cleanups")
            .insert({
              auth_user_id: createdUserId,
              house_id: targetHouseCheck?.id || null,
              reason: "claim_compensation",
              status: "failed",
              error_message: delAuthErrorMessage,
              attempts: 1,
              last_attempt_at: new Date().toISOString(),
            });

          if (cleanupInsertErr) {
            console.error(
              `CRITICAL: Failed to record pending auth cleanup for user ${createdUserId}:`,
              cleanupInsertErr.code ?? "db_error",
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL: Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown instanceof Error ? cleanupThrown.name : "UnknownError",
          );
        }

        return jsonErr(
          "Registration could not be completed. Please try again later.",
          500,
        );
      }

      console.info(
        `register-household: successfully compensated Auth user ${createdUserId} for operation ${operationUuid}`,
      );

      try {
        const { error: updateOpErr } = await adminClient
          .from("household_registration_operations")
          .update({
            status: "compensated",
            error_code: "claim_rejected",
            updated_at: new Date().toISOString(),
          })
          .eq("operation_uuid", operationUuid);

        if (updateOpErr) {
          console.error(
            "register-household: failed to update operation to compensated:",
            updateOpErr.code ?? "db_error",
          );
        }
      } catch (updateThrown) {
        console.error(
          "register-household: exception updating operation to compensated:",
          updateThrown instanceof Error ? updateThrown.name : "UnknownError",
        );
      }

      return jsonErr(
        "Unable to register this household online. If this is your house, please contact the Mahall Committee office.",
        400,
      );
    }

    // Outcome is unknown/uncertain: preserve Auth user for reconciliation
    console.warn(
      `register-household: claim status unknown for operation ${operationUuid} (user ${createdUserId}). Preserving Auth identity for reconciliation.`,
      opCheckErr?.code ?? "unknown",
    );

    return jsonErr(
      "Registration status could not be confirmed. Please try signing in, or contact the Mahall Committee office.",
      500,
    );
  } catch (error) {
    console.error(
      "register-household unhandled error:",
      error instanceof Error ? error.name : "UnknownError",
    );
    if (createdUserId && !claimRpcStarted) {
      let delAuthErrorMessage: string | null = null;
      try {
        const { error: delAuthErr } =
          await adminClient.auth.admin.deleteUser(createdUserId);
        if (delAuthErr) {
          delAuthErrorMessage =
            delAuthErr.message || "Auth user deletion rejected";
        }
      } catch (delThrown) {
        delAuthErrorMessage =
          delThrown instanceof Error ? delThrown.message : String(delThrown);
      }

      if (delAuthErrorMessage !== null) {
        console.error(
          `COMPENSATION ALERT (outer catch): Failed to delete Auth user ${createdUserId}`,
        );

        try {
          const { error: updateOpErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "compensation_failed",
              error_code: "compensation_delete_failed",
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (updateOpErr) {
            console.error(
              "Failed to update operation to compensation_failed in outer catch:",
              updateOpErr.code ?? "db_error",
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to compensation_failed in outer catch:",
            updateThrown instanceof Error ? updateThrown.name : "UnknownError",
          );
        }

        try {
          const { error: cleanupInsertErr } = await adminClient
            .from("pending_auth_cleanups")
            .insert({
              auth_user_id: createdUserId,
              reason: "claim_compensation",
              status: "failed",
              error_message: delAuthErrorMessage,
              attempts: 1,
              last_attempt_at: new Date().toISOString(),
            });

          if (cleanupInsertErr) {
            console.error(
              `CRITICAL (outer catch): Failed to record pending auth cleanup for user ${createdUserId}:`,
              cleanupInsertErr.code ?? "db_error",
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL (outer catch): Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown instanceof Error ? cleanupThrown.name : "UnknownError",
          );
        }
      } else {
        try {
          const { error: updateOpErr } = await adminClient
            .from("household_registration_operations")
            .update({
              status: "failed",
              error_code: "pre_claim_unhandled_error",
              updated_at: new Date().toISOString(),
            })
            .eq("operation_uuid", operationUuid);

          if (updateOpErr) {
            console.error(
              "Failed to update operation to failed in outer catch:",
              updateOpErr.code ?? "db_error",
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to failed in outer catch:",
            updateThrown instanceof Error ? updateThrown.name : "UnknownError",
          );
        }
      }
    }
    return jsonErr("An unexpected error occurred during registration", 500);
  }
}
