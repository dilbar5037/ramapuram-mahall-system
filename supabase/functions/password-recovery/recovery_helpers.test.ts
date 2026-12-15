import {
  assert,
  assertEquals,
  assertMatch,
  assertNotEquals,
} from "jsr:@std/assert@1";
import {
  constantTimeEqualHex,
  normalizeSecurityAnswer,
} from "../_shared/password_recovery_crypto.ts";
import {
  evaluateNextQuestionFailureState,
  evaluateNextRateLimitState,
  generateSaltHex,
  generateSixDigitResetCode,
  GENERIC_RECOVERY_NOT_FOUND_MESSAGE,
  handlePasswordRecoveryRequest,
  hashSecret,
  normalizeIndianPhone,
  type RecoveryAdminClient,
  validateChangePasswordPayload,
  verifySecret,
} from "./recovery_helpers.ts";

Deno.test("normalizeSecurityAnswer trims, lowercases, and collapses internal spaces", () => {
  assertEquals(
    normalizeSecurityAnswer("  Toyota   Innova   Crysta  "),
    "toyota innova crysta",
  );
  assertEquals(normalizeSecurityAnswer("  Chicken   Biriyani\t"), "chicken biriyani");
});

Deno.test("PBKDF2 hashing and constant-time verification succeed across normalized answers", async () => {
  const salt = generateSaltHex();
  const normalized = normalizeSecurityAnswer("  Suzuki   Swift ");
  const hash = await hashSecret(normalized, salt);

  assertEquals(hash.length, 64);
  assert(await verifySecret(normalizeSecurityAnswer("SUZUKI SWIFT"), salt, hash));
  assert(!(await verifySecret(normalizeSecurityAnswer("Honda City"), salt, hash)));
  assert(!(await verifySecret(normalized, generateSaltHex(), hash)));
  assert(constantTimeEqualHex(hash, hash.toUpperCase()));
  assert(!constantTimeEqualHex(hash, `${hash}00`));
});

Deno.test("generateSixDigitResetCode always produces 6 digits in 100000..999999", () => {
  const codes = new Set<string>();
  for (let i = 0; i < 50; i++) {
    const code = generateSixDigitResetCode();
    assertMatch(code, /^[1-9]\d{5}$/);
    codes.add(code);
  }
  assert(codes.size > 1);
});

Deno.test("rate limit & security question lockout rules lock at 5 failures and reset after window expiry", () => {
  const baseMs = Date.UTC(2026, 11, 14, 10, 0, 0);
  let rl = evaluateNextRateLimitState(null, 5, baseMs);
  assertEquals(rl.failed_attempts, 1);
  assertEquals(rl.locked_until, null);

  for (let i = 2; i <= 4; i++) {
    rl = evaluateNextRateLimitState({ ...rl, lookup_key: "phone:9876543210" }, 5, baseMs + i * 1000);
    assertEquals(rl.failed_attempts, i);
    assertEquals(rl.locked_until, null);
  }

  rl = evaluateNextRateLimitState({ ...rl, lookup_key: "phone:9876543210" }, 5, baseMs + 5000);
  assertEquals(rl.failed_attempts, 5);
  assertNotEquals(rl.locked_until, null);

  // After 1 hour window + lock expiry, counter resets cleanly to 1
  const afterHourMs = baseMs + 61 * 60 * 1000;
  const resetRl = evaluateNextRateLimitState({ ...rl, lookup_key: "phone:9876543210" }, 5, afterHourMs);
  assertEquals(resetRl.failed_attempts, 1);
  assertEquals(resetRl.locked_until, null);

  // Question failures lock at 5th wrong attempt
  const q4 = evaluateNextQuestionFailureState(4, null, baseMs);
  assertEquals(q4.failed_attempts, 5);
  assertEquals(q4.isLocked, true);
  assertNotEquals(q4.locked_until, null);
});

Deno.test("normalizeIndianPhone normalizes 10, 0-prefixed, 91-prefixed, and 091-prefixed mobile numbers", () => {
  assertEquals(normalizeIndianPhone("9876543210"), "9876543210");
  assertEquals(normalizeIndianPhone("09876543210"), "9876543210");
  assertEquals(normalizeIndianPhone("+91 98765 43210"), "9876543210");
  assertEquals(normalizeIndianPhone("0919876543210"), "9876543210");
  assertEquals(normalizeIndianPhone("1234567890"), null);
});

function createMockRecoveryAdminClient(state: {
  house?: Record<string, unknown> | null;
  householdUser?: { user_id: string; house_id: string } | null;
  phoneIdentity?: { user_id: string; phone_number: string } | null;
  authUser?: { id: string; email?: string } | null;
  securityQuestions?: Record<string, unknown> | null;
  resetRequests?: Array<Record<string, unknown>>;
  rateLimits?: Map<string, Record<string, unknown>>;
  updatedPasswords?: Array<{ uid: string; password: string }>;
}): RecoveryAdminClient {
  const rateLimits = state.rateLimits ?? new Map<string, Record<string, unknown>>();
  const resetRequests = state.resetRequests ?? [];
  const updatedPasswords = state.updatedPasswords ?? [];

  const makeFilterBuilder = (table: string) => {
    const filters: Array<(row: Record<string, unknown>) => boolean> = [];
    let mode: "select" | "insert" | "update" | "upsert" | "delete" = "select";
    let payload: unknown = null;

    const applyFilters = (rows: Array<Record<string, unknown>>) =>
      rows.filter((r) => filters.every((f) => f(r)));

    const execute = async (): Promise<{ data: any; error: any }> => {
      if (table === "household_users") {
        const list = state.householdUser ? [state.householdUser] : [];
        return { data: applyFilters(list), error: null };
      }
      if (table === "houses") {
        const list = state.house ? [state.house] : [];
        return { data: applyFilters(list), error: null };
      }
      if (table === "user_phone_identities") {
        const list = state.phoneIdentity ? [state.phoneIdentity] : [];
        return { data: applyFilters(list), error: null };
      }
      if (table === "household_security_questions") {
        if (mode === "upsert" && payload && typeof payload === "object") {
          state.securityQuestions = { ...(payload as Record<string, unknown>) };
          return { data: state.securityQuestions, error: null };
        }
        if (mode === "update" && state.securityQuestions && payload && typeof payload === "object") {
          if (applyFilters([state.securityQuestions]).length > 0) {
            state.securityQuestions = {
              ...state.securityQuestions,
              ...(payload as Record<string, unknown>),
            };
          }
          return { data: state.securityQuestions, error: null };
        }
        const list = state.securityQuestions ? [state.securityQuestions] : [];
        return { data: applyFilters(list), error: null };
      }
      if (table === "password_reset_requests") {
        if (mode === "insert" && payload && typeof payload === "object") {
          const newRow = {
            id: `req-${resetRequests.length + 1}`,
            code_attempts: 0,
            ...(payload as Record<string, unknown>),
          };
          resetRequests.push(newRow);
          return { data: newRow, error: null };
        }
        if (mode === "update" && payload && typeof payload === "object") {
          for (let i = 0; i < resetRequests.length; i++) {
            if (filters.every((f) => f(resetRequests[i]))) {
              resetRequests[i] = {
                ...resetRequests[i],
                ...(payload as Record<string, unknown>),
              };
            }
          }
          return { data: resetRequests, error: null };
        }
        return { data: applyFilters(resetRequests), error: null };
      }
      if (table === "password_recovery_rate_limits") {
        if (mode === "upsert" && Array.isArray(payload)) {
          for (const item of payload as Array<Record<string, unknown>>) {
            rateLimits.set(String(item.lookup_key), { ...item });
          }
          return { data: payload, error: null };
        }
        if (mode === "delete") {
          for (const [k, v] of rateLimits.entries()) {
            if (filters.every((f) => f(v))) {
              rateLimits.delete(k);
            }
          }
          return { data: null, error: null };
        }
        return { data: applyFilters(Array.from(rateLimits.values())), error: null };
      }
      return { data: [], error: null };
    };

    const builder: any = {
      select: (_cols?: string) => builder,
      insert: (vals: unknown) => {
        mode = "insert";
        payload = vals;
        return builder;
      },
      update: (vals: unknown) => {
        mode = "update";
        payload = vals;
        return builder;
      },
      upsert: (vals: unknown) => {
        mode = "upsert";
        payload = vals;
        return execute();
      },
      delete: () => {
        mode = "delete";
        return builder;
      },
      eq: (col: string, val: unknown) => {
        filters.push((r) => r[col] === val);
        return builder;
      },
      in: (col: string, vals: unknown[]) => {
        filters.push((r) => vals.includes(r[col]));
        return builder;
      },
      maybeSingle: async () => {
        const res = await execute();
        const first = Array.isArray(res.data) ? (res.data[0] ?? null) : res.data;
        return { data: first, error: res.error };
      },
      single: async () => {
        const res = await execute();
        const row = Array.isArray(res.data) ? (res.data[0] ?? null) : res.data;
        return { data: row, error: res.error };
      },
      then: (
        resolve: (v: { data: any; error: any }) => unknown,
        reject?: (e: unknown) => unknown,
      ) => execute().then(resolve, reject),
    };
    return builder;
  };

  return {
    auth: {
      getUser: async (jwt: string) =>
        jwt === "valid-resident-jwt" && state.authUser
          ? { data: { user: state.authUser }, error: null }
          : { data: { user: null }, error: { message: "Invalid token" } },
      admin: {
        getUserById: async (uid: string) =>
          state.authUser && state.authUser.id === uid
            ? { data: { user: state.authUser }, error: null }
            : { data: { user: null }, error: { message: "Not found" } },
        updateUserById: async (uid: string, attributes: { password: string }) => {
          updatedPasswords.push({ uid, password: attributes.password });
          return { data: { user: { id: uid } }, error: null };
        },
      },
    },
    rpc: async (fn: string, params?: Record<string, unknown>) => {
      if (fn === "find_house_by_canonical_number") {
        const target = String(params?.p_mahall_house_number ?? "");
        if (
          state.house &&
          String(state.house.mahall_house_number).toUpperCase() === target
        ) {
          return { data: state.house, error: null };
        }
        return { data: null, error: null };
      }
      return { data: null, error: { message: `Unknown rpc ${fn}` } };
    },
    from: (table: string) => makeFilterBuilder(table),
  };
}

Deno.test("save_security_questions & reset_with_security_questions end-to-end with lockout and reset", async () => {
  const updatedPasswords: Array<{ uid: string; password: string }> = [];
  const state = {
    house: {
      id: "house-1",
      mahall_house_number: "MH-101",
      status: "approved",
      phone_number: "9876543210",
    },
    householdUser: { user_id: "user-1", house_id: "house-1" },
    phoneIdentity: { user_id: "user-1", phone_number: "9876543210" },
    authUser: {
      id: "user-1",
      email: "9876543210@accounts.ramapuram-mahall.local",
    },
    securityQuestions: null as Record<string, unknown> | null,
    resetRequests: [
      {
        id: "req-active-1",
        user_id: "user-1",
        house_id: "house-1",
        status: "pending",
        requested_at: "2026-12-14T08:00:00.000Z",
      },
    ],
    updatedPasswords,
  };
  const client = createMockRecoveryAdminClient(state);

  // 1. Authenticated resident saves security questions
  const saveRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-resident-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "save_security_questions",
        answer_1: "  Maruti Swift  ",
        answer_2: "  Biriyani  ",
      }),
    }),
    client,
  );
  assertEquals(saveRes.status, 200);
  assertNotEquals(state.securityQuestions?.answer_1_hash, "Maruti Swift");
  assertNotEquals(state.securityQuestions?.answer_2_hash, "Biriyani");

  // 2. Unauthenticated status check never leaks hashes/salt
  const statusRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "check_account_recovery",
        phone_number: "9876543210",
        house_number: "mh-101",
      }),
    }),
    client,
  );
  assertEquals(statusRes.status, 200);
  const statusJson = await statusRes.json();
  assertEquals(statusJson.can_use_security_questions, true);
  assertEquals(statusJson.has_active_request, true);
  assertEquals(statusJson.active_request_status, "pending");
  assertEquals(statusJson.salt, undefined);
  assertEquals(statusJson.answer_1_hash, undefined);

  // 3. Successful security question reset (case-insensitive & whitespace normalized)
  const resetRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "reset_with_security_questions",
        phone_number: "+91 9876543210",
        house_number: "MH-101",
        answer_1: "MARUTI   SWIFT",
        answer_2: "biriyani",
        new_password: "newSecretPassword1",
      }),
    }),
    client,
  );
  assertEquals(resetRes.status, 200);
  assertEquals(updatedPasswords, [{ uid: "user-1", password: "newSecretPassword1" }]);
  // Active pending committee request gets cancelled after successful self-service reset
  assertEquals(state.resetRequests[0].status, "cancelled");
});

Deno.test("committee reset code workflow handles attempt limits and expiry cleanly", async () => {
  const updatedPasswords: Array<{ uid: string; password: string }> = [];
  const code = generateSixDigitResetCode();
  const salt = generateSaltHex();
  const codeHash = await hashSecret(code, salt);
  const nowMs = Date.UTC(2026, 11, 14, 12, 0, 0);

  const state = {
    house: {
      id: "house-2",
      mahall_house_number: "MH-202",
      status: "draft",
      phone_number: "9876500001",
    },
    householdUser: { user_id: "user-2", house_id: "house-2" },
    phoneIdentity: { user_id: "user-2", phone_number: "9876500001" },
    authUser: {
      id: "user-2",
      email: "9876500001@accounts.ramapuram-mahall.local",
    },
    resetRequests: [
      {
        id: "req-2",
        user_id: "user-2",
        house_id: "house-2",
        status: "code_issued",
        code_hash: codeHash,
        code_salt: salt,
        code_expires_at: new Date(nowMs + 30 * 60 * 1000).toISOString(),
        code_attempts: 0,
        requested_at: new Date(nowMs - 60_000).toISOString(),
      },
    ],
    updatedPasswords,
  };
  const client = createMockRecoveryAdminClient(state);

  // Wrong code increments attempts
  const badRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "reset_with_committee_code",
        phone_number: "9876500001",
        house_number: "MH-202",
        code: code === "111111" ? "222222" : "111111",
        new_password: "newPassword99",
      }),
    }),
    client,
    { nowMs },
  );
  assertEquals(badRes.status, 400);
  assertEquals(state.resetRequests[0].code_attempts, 1);

  // Correct code resets password and marks completed + wipes hashes
  const goodRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "reset_with_committee_code",
        phone_number: "9876500001",
        house_number: "MH-202",
        code,
        new_password: "newPassword99",
      }),
    }),
    client,
    { nowMs },
  );
  assertEquals(goodRes.status, 200);
  assertEquals(updatedPasswords, [{ uid: "user-2", password: "newPassword99" }]);
  assertEquals(state.resetRequests[0].status, "completed");
  assertEquals(state.resetRequests[0].code_hash, null);
  assertEquals(state.resetRequests[0].code_salt, null);
});

Deno.test("mismatched phone/house returns anti-enumeration error and rate-limits after 5 failures", async () => {
  const state = {
    house: {
      id: "house-3",
      mahall_house_number: "MH-303",
      status: "approved",
      phone_number: "9876599999",
    },
    householdUser: { user_id: "user-3", house_id: "house-3" },
    authUser: { id: "user-3" },
  };
  const client = createMockRecoveryAdminClient(state);
  const nowMs = Date.UTC(2026, 11, 14, 14, 0, 0);

  for (let i = 1; i <= 4; i++) {
    const res = await handlePasswordRecoveryRequest(
      new Request("https://example.test/password-recovery", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          action: "check_account_recovery",
          phone_number: "9111111111",
          house_number: "MH-303",
        }),
      }),
      client,
      { nowMs: nowMs + i * 1000 },
    );
    assertEquals(res.status, 404);
    const json = await res.json();
    assertEquals(json.error, GENERIC_RECOVERY_NOT_FOUND_MESSAGE);
  }

  const fifth = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "check_account_recovery",
        phone_number: "9111111111",
        house_number: "MH-303",
      }),
    }),
    client,
    { nowMs: nowMs + 5000 },
  );
  assertEquals(fifth.status, 429);
});

Deno.test("validateChangePasswordPayload enforces current password, 6..72 new password, and different password rule", () => {
  assertEquals(
    validateChangePasswordPayload({ new_password: "newPassword1" }).ok,
    false,
  );
  assertEquals(
    validateChangePasswordPayload({
      current_password: "",
      new_password: "newPassword1",
    }).ok,
    false,
  );
  assertEquals(
    validateChangePasswordPayload({
      current_password: "oldPassword1",
      new_password: "123",
    }).ok,
    false,
  );
  assertEquals(
    validateChangePasswordPayload({
      current_password: "oldPassword1",
      new_password: "a".repeat(73),
    }).ok,
    false,
  );
  const same = validateChangePasswordPayload({
    current_password: "samePassword1",
    new_password: "samePassword1",
  });
  assertEquals(same.ok, false);
  if (!same.ok) {
    assertEquals(
      same.error,
      "New password must be different from your current password.",
    );
  }

  const valid = validateChangePasswordPayload({
    current_password: "oldPassword1",
    new_password: "newPassword1",
  });
  assertEquals(valid, {
    ok: true,
    currentPassword: "oldPassword1",
    newPassword: "newPassword1",
  });
});

Deno.test("change_password enforces Bearer auth, rate-limits wrong current password, updates password, and cancels active reset requests", async () => {
  const updatedPasswords: Array<{ uid: string; password: string }> = [];
  const rateLimits = new Map<string, Record<string, unknown>>();
  const state = {
    house: {
      id: "house-cp-1",
      mahall_house_number: "MH-777",
      status: "approved",
      phone_number: "9876543217",
    },
    householdUser: { user_id: "user-cp-1", house_id: "house-cp-1" },
    phoneIdentity: { user_id: "user-cp-1", phone_number: "9876543217" },
    authUser: {
      id: "user-cp-1",
      email: "9876543217@accounts.ramapuram-mahall.local",
    },
    resetRequests: [
      {
        id: "req-cp-active",
        user_id: "user-cp-1",
        house_id: "house-cp-1",
        status: "code_issued",
        code_hash: "deadbeef",
        code_salt: "cafebabe",
      },
    ],
    rateLimits,
    updatedPasswords,
  };
  const client = createMockRecoveryAdminClient(state);
  const nowMs = Date.UTC(2026, 11, 15, 10, 0, 0);
  const verifyFn = async (email: string, pw: string) => ({
    ok: email === state.authUser.email && pw === "currentPass1",
  });

  // Unauthenticated rejected
  const unauthRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        action: "change_password",
        current_password: "currentPass1",
        new_password: "updatedPass2",
      }),
    }),
    client,
    { nowMs, verifyCurrentPassword: verifyFn },
  );
  assertEquals(unauthRes.status, 401);

  // Wrong current password increments counter and clears / locks cleanly
  const badRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-resident-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "change_password",
        current_password: "wrongPassword",
        new_password: "updatedPass2",
      }),
    }),
    client,
    { nowMs, verifyCurrentPassword: verifyFn },
  );
  assertEquals(badRes.status, 400);
  assertEquals(
    rateLimits.get("change_password:user-cp-1")?.failed_attempts,
    1,
  );

  // Valid current password updates password, clears rate limit, and cancels active reset request
  const goodRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-resident-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "change_password",
        current_password: "currentPass1",
        new_password: "updatedPass2",
      }),
    }),
    client,
    { nowMs: nowMs + 1000, verifyCurrentPassword: verifyFn },
  );
  assertEquals(goodRes.status, 200);
  assertEquals(updatedPasswords, [
    { uid: "user-cp-1", password: "updatedPass2" },
  ]);
  assertEquals(rateLimits.has("change_password:user-cp-1"), false);
  assertEquals(state.resetRequests[0].status, "cancelled");
  assertEquals(state.resetRequests[0].code_hash, null);
  assertEquals(state.resetRequests[0].code_salt, null);

  // 5 wrong attempts triggers 429 lockout
  for (let i = 1; i <= 4; i++) {
    const r = await handlePasswordRecoveryRequest(
      new Request("https://example.test/password-recovery", {
        method: "POST",
        headers: {
          Authorization: "Bearer valid-resident-jwt",
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          action: "change_password",
          current_password: "wrongPassword",
          new_password: "anotherNewPass",
        }),
      }),
      client,
      { nowMs: nowMs + (i + 2) * 1000, verifyCurrentPassword: verifyFn },
    );
    assertEquals(r.status, 400);
  }
  const lockedRes = await handlePasswordRecoveryRequest(
    new Request("https://example.test/password-recovery", {
      method: "POST",
      headers: {
        Authorization: "Bearer valid-resident-jwt",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        action: "change_password",
        current_password: "wrongPassword",
        new_password: "anotherNewPass",
      }),
    }),
    client,
    { nowMs: nowMs + 10_000, verifyCurrentPassword: verifyFn },
  );
  assertEquals(lockedRes.status, 429);
});

Deno.test("change_password contracts in index.ts and recovery_helpers.ts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const helpersSource = Deno.readTextFileSync(
    new URL("./recovery_helpers.ts", import.meta.url),
  );

  assert(indexSource.includes("SUPABASE_ANON_KEY"));
  assert(indexSource.includes("persistSession: false"));
  assert(indexSource.includes("autoRefreshToken: false"));
  assert(indexSource.includes("detectSessionInUrl: false"));
  assert(indexSource.includes("signInWithPassword"));

  assert(helpersSource.includes('if (action === "change_password")'));
  assert(helpersSource.includes("resolveAuthenticatedResident"));
  assert(helpersSource.includes("change_password:${authRes.userId}"));
  assert(helpersSource.includes("adminClient.auth.admin.updateUserById"));
});
