import {
  generateSaltHex,
  generateSixDigitResetCode,
  hashSecret,
  SECURITY_QUESTION_1,
  SECURITY_QUESTION_2,
  validateSecurityAnswer,
  verifySecret,
} from "../_shared/password_recovery_crypto.ts";

export {
  generateSaltHex,
  generateSixDigitResetCode,
  hashSecret,
  SECURITY_QUESTION_1,
  SECURITY_QUESTION_2,
  validateSecurityAnswer,
  verifySecret,
};

export const RECOVERY_LOOKUP_WINDOW_MS = 60 * 60 * 1000; // 1 hour
export const RECOVERY_LOOKUP_MAX_FAILURES = 5;
export const RECOVERY_IP_MAX_FAILURES = 15;
export const SECURITY_QUESTIONS_MAX_FAILURES = 5;
export const SECURITY_QUESTIONS_LOCK_MS = 60 * 60 * 1000; // 1 hour
export const CHANGE_PASSWORD_MAX_FAILURES = 5;
export const STAFF_RESET_REQUEST_MAX_PER_HOUR = 5;
export const STAFF_RESET_VERIFY_MAX_FAILURES = 5;
export const RESOLVE_ROUTE_MAX_PER_HOUR = 10;
export const COMMITTEE_CODE_MAX_ATTEMPTS = 5;
export const COMMITTEE_CODE_TTL_MS = 30 * 60 * 1000; // 30 minutes
export const ACTIVE_HOUSE_STATUSES = new Set(["draft", "pending", "approved"]);
export const GENERIC_RECOVERY_NOT_FOUND_MESSAGE =
  "No active household account matches the provided mobile number and house number.";
export const STAFF_RESET_NEUTRAL_MESSAGE =
  "If an active committee account matches this mobile number, your reset request has been sent to the Admin.";
export const STAFF_ROLE_CEILING_MESSAGE =
  "Committee and admin accounts cannot use household password recovery. Committee members must request a reset code from an Admin.";

export const RECOVERY_CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function corsOk(): Response {
  return new Response(null, { status: 204, headers: RECOVERY_CORS_HEADERS });
}

export function jsonOk(
  body: unknown,
  status = 200,
  additionalHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...RECOVERY_CORS_HEADERS,
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

export function jsonErr(
  message: string,
  status = 400,
  additionalHeaders: Record<string, string> = {},
  extraFields: Record<string, unknown> = {},
): Response {
  return new Response(JSON.stringify({ ...extraFields, error: message }), {
    status,
    headers: {
      ...RECOVERY_CORS_HEADERS,
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

export function normalizeIndianPhone(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const digits = raw.replace(/\D/g, "");
  let candidate: string | null = null;
  if (digits.length === 10) candidate = digits;
  else if (digits.length === 11 && digits.startsWith("0")) {
    candidate = digits.slice(1);
  } else if (digits.length === 12 && digits.startsWith("91")) {
    candidate = digits.slice(2);
  } else if (digits.length === 13 && digits.startsWith("091")) {
    candidate = digits.slice(3);
  }
  if (!candidate || !/^[6-9]\d{9}$/.test(candidate)) {
    return null;
  }
  return candidate;
}

export function normalizeHouseNumber(raw: unknown): string {
  return typeof raw === "string" ? raw.trim().toUpperCase() : "";
}

export function validateHouseNumber(
  raw: unknown,
): { ok: true; value: string } | { ok: false; error: string } {
  const canonical = normalizeHouseNumber(raw);
  if (!canonical) {
    return { ok: false, error: "Mahall house number is required" };
  }
  if (canonical.length > 20) {
    return { ok: false, error: "Invalid Mahall house number format" };
  }
  return { ok: true, value: canonical };
}

export function validateResidentPassword(
  raw: unknown,
): { ok: true; value: string } | { ok: false; error: string } {
  if (typeof raw !== "string" || !raw) {
    return { ok: false, error: "New password is required" };
  }
  if (raw.length < 6 || raw.length > 72) {
    return {
      ok: false,
      error: "Password must be between 6 and 72 characters long",
    };
  }
  return { ok: true, value: raw };
}

export function validateChangePasswordPayload(
  body: Record<string, unknown>,
):
  | { ok: true; currentPassword: string; newPassword: string }
  | { ok: false; error: string } {
  const currentPassword = body.current_password;
  if (typeof currentPassword !== "string" || currentPassword.length === 0) {
    return { ok: false, error: "Current password is required." };
  }

  const newPwRes = validateResidentPassword(body.new_password);
  if (!newPwRes.ok) {
    return newPwRes;
  }

  if (newPwRes.value === currentPassword) {
    return {
      ok: false,
      error: "New password must be different from your current password.",
    };
  }

  return {
    ok: true,
    currentPassword,
    newPassword: newPwRes.value,
  };
}

export function validateSixDigitCode(
  raw: unknown,
): { ok: true; value: string } | { ok: false; error: string } {
  if (typeof raw !== "string") {
    return { ok: false, error: "6-digit reset code is required" };
  }
  const clean = raw.trim();
  if (!/^\d{6}$/.test(clean)) {
    return { ok: false, error: "Reset code must be a 6-digit number" };
  }
  return { ok: true, value: clean };
}

export function extractPhoneInput(
  body: Record<string, unknown>,
): { ok: true; phone: string } | { ok: false; error: string } {
  const rawPhone =
    body.phone_number ?? body.login_phone ?? body.phone ?? body.mobile_number;
  const phone = normalizeIndianPhone(rawPhone);
  if (!phone) {
    return {
      ok: false,
      error: "Please enter a valid 10-digit Indian mobile number",
    };
  }
  return { ok: true, phone };
}

export function extractPhoneAndHouseInputs(
  body: Record<string, unknown>,
):
  | { ok: true; phone: string; houseNumber: string }
  | { ok: false; error: string } {
  const rawPhone =
    body.phone_number ?? body.login_phone ?? body.phone ?? body.mobile_number;
  const phone = normalizeIndianPhone(rawPhone);
  if (!phone) {
    return {
      ok: false,
      error: "Please enter a valid 10-digit Indian login mobile number",
    };
  }

  const houseRes = validateHouseNumber(
    body.house_number ?? body.mahall_house_number,
  );
  if (!houseRes.ok) {
    return houseRes;
  }

  return { ok: true, phone, houseNumber: houseRes.value };
}

export function extractTrustedClientIp(
  req: Request,
  remoteAddr?: { transport: string; hostname?: string } | null,
): string | null {
  const cfIp = req.headers.get("cf-connecting-ip");
  if (cfIp && cfIp.trim().length > 0 && cfIp.trim().length <= 45) {
    const clean = cfIp.trim();
    if (!/[\s,/%]/.test(clean)) {
      return clean;
    }
  }
  if (remoteAddr?.transport === "tcp" && typeof remoteAddr.hostname === "string") {
    const clean = remoteAddr.hostname.trim();
    if (clean && clean.length <= 45 && !/[\s,/%]/.test(clean)) {
      return clean;
    }
  }
  return null;
}

export interface RecoveryRateLimitRow {
  lookup_key: string;
  failed_attempts: number;
  window_started_at: string;
  locked_until: string | null;
}

export function evaluateNextRateLimitState(
  existing: RecoveryRateLimitRow | null,
  maxFailures: number,
  nowMs: number,
): RecoveryRateLimitRow {
  const windowExpired =
    !existing ||
    nowMs - Date.parse(existing.window_started_at) >= RECOVERY_LOOKUP_WINDOW_MS;
  const lockExpired =
    !existing?.locked_until || Date.parse(existing.locked_until) <= nowMs;

  const baseCount =
    !existing || (windowExpired && lockExpired) ? 0 : existing.failed_attempts;
  const nextCount = baseCount + 1;
  const nextWindowStart =
    !existing || (windowExpired && lockExpired)
      ? new Date(nowMs).toISOString()
      : existing.window_started_at;
  const lockedUntil =
    nextCount >= maxFailures
      ? new Date(nowMs + RECOVERY_LOOKUP_WINDOW_MS).toISOString()
      : null;

  return {
    lookup_key: existing?.lookup_key ?? "",
    failed_attempts: nextCount,
    window_started_at: nextWindowStart,
    locked_until: lockedUntil,
  };
}

export function evaluateNextQuestionFailureState(
  failedAttempts: number,
  lockedUntil: string | null,
  nowMs: number,
): { failed_attempts: number; locked_until: string | null; isLocked: boolean } {
  const previousLockActive =
    Boolean(lockedUntil) && Date.parse(lockedUntil!) > nowMs;
  const previousLockExpired =
    Boolean(lockedUntil) && Date.parse(lockedUntil!) <= nowMs;

  if (previousLockActive) {
    return {
      failed_attempts: failedAttempts,
      locked_until: lockedUntil,
      isLocked: true,
    };
  }

  const baseAttempts = previousLockExpired ? 0 : Math.max(0, failedAttempts);
  const nextAttempts = baseAttempts + 1;
  if (nextAttempts >= SECURITY_QUESTIONS_MAX_FAILURES) {
    return {
      failed_attempts: nextAttempts,
      locked_until: new Date(nowMs + SECURITY_QUESTIONS_LOCK_MS).toISOString(),
      isLocked: true,
    };
  }

  return {
    failed_attempts: nextAttempts,
    locked_until: null,
    isLocked: false,
  };
}

export interface RecoveryAdminClient {
  auth: {
    getUser(jwt: string): Promise<{
      data: { user: { id: string; email?: string } | null };
      error: { message?: string } | null;
    }>;
    admin: {
      getUserById(uid: string): Promise<{
        data: { user: { id: string; email?: string } | null } | null;
        error: { message?: string } | null;
      }>;
      updateUserById(
        uid: string,
        attributes: { password: string },
      ): Promise<{
        data?: unknown;
        error: { message?: string } | null;
      }>;
    };
  };
  rpc(
    fn: string,
    params?: Record<string, unknown>,
  ): Promise<{
    data: unknown;
    error: { code?: string; message?: string } | null;
  }>;
  from(table: string): any;
}

export interface MatchedHouseholdAccount {
  userId: string;
  houseId: string;
  mahallHouseNumber: string;
  phoneNumber: string;
  status: string;
}

export function buildLookupKeys(
  phone: string,
  houseNumber: string,
  clientIp: string | null,
): Array<{ key: string; maxFailures: number }> {
  const keys: Array<{ key: string; maxFailures: number }> = [
    { key: `phone:${phone}`, maxFailures: RECOVERY_LOOKUP_MAX_FAILURES },
    {
      key: `house:${houseNumber}`,
      maxFailures: RECOVERY_LOOKUP_MAX_FAILURES,
    },
  ];
  if (clientIp) {
    keys.push({ key: `ip:${clientIp}`, maxFailures: RECOVERY_IP_MAX_FAILURES });
  }
  return keys;
}

export async function checkLookupRateLimit(
  adminClient: RecoveryAdminClient,
  keys: Array<{ key: string; maxFailures: number }>,
  nowMs: number,
): Promise<{ limited: false } | { limited: true; retryAfterSeconds: number }> {
  const { data: rows, error } = await adminClient
    .from("password_recovery_rate_limits")
    .select("lookup_key, failed_attempts, window_started_at, locked_until")
    .in(
      "lookup_key",
      keys.map((k) => k.key),
    );

  if (error || !Array.isArray(rows)) {
    return { limited: false };
  }

  let maxLockedMs = 0;
  for (const row of rows as RecoveryRateLimitRow[]) {
    if (row.locked_until) {
      const lockMs = Date.parse(row.locked_until);
      if (lockMs > nowMs && lockMs > maxLockedMs) {
        maxLockedMs = lockMs;
      }
    }
  }

  if (maxLockedMs > nowMs) {
    return {
      limited: true,
      retryAfterSeconds: Math.max(1, Math.ceil((maxLockedMs - nowMs) / 1000)),
    };
  }

  return { limited: false };
}

export async function recordLookupFailure(
  adminClient: RecoveryAdminClient,
  keys: Array<{ key: string; maxFailures: number }>,
  nowMs: number,
): Promise<number | null> {
  const { data: existingRows } = await adminClient
    .from("password_recovery_rate_limits")
    .select("lookup_key, failed_attempts, window_started_at, locked_until")
    .in(
      "lookup_key",
      keys.map((k) => k.key),
    );

  const byKey = new Map<string, RecoveryRateLimitRow>();
  if (Array.isArray(existingRows)) {
    for (const r of existingRows as RecoveryRateLimitRow[]) {
      byKey.set(r.lookup_key, r);
    }
  }

  let lockedUntilMs: number | null = null;
  const upserts = keys.map((entry) => {
    const next = evaluateNextRateLimitState(
      byKey.get(entry.key) ?? null,
      entry.maxFailures,
      nowMs,
    );
    if (next.locked_until) {
      const ms = Date.parse(next.locked_until);
      if (!lockedUntilMs || ms > lockedUntilMs) {
        lockedUntilMs = ms;
      }
    }
    return {
      lookup_key: entry.key,
      failed_attempts: next.failed_attempts,
      window_started_at: next.window_started_at,
      locked_until: next.locked_until,
    };
  });

  await adminClient
    .from("password_recovery_rate_limits")
    .upsert(upserts, { onConflict: "lookup_key" });

  return lockedUntilMs && lockedUntilMs > nowMs
    ? Math.max(1, Math.ceil((lockedUntilMs - nowMs) / 1000))
    : null;
}

export async function clearPhoneHouseRateLimits(
  adminClient: RecoveryAdminClient,
  phone: string,
  houseNumber: string,
): Promise<void> {
  await adminClient
    .from("password_recovery_rate_limits")
    .delete()
    .in("lookup_key", [`phone:${phone}`, `house:${houseNumber}`]);
}

export async function resolveActiveHouseholdForRecovery(
  adminClient: RecoveryAdminClient,
  phone: string,
  canonicalHouseNumber: string,
): Promise<
  | { ok: true; account: MatchedHouseholdAccount }
  | { ok: false; reason: "not_found" | "server_error" }
> {
  const { data: houseRaw, error: houseErr } = await adminClient.rpc(
    "find_house_by_canonical_number",
    { p_mahall_house_number: canonicalHouseNumber },
  );

  if (houseErr) {
    console.error("password-recovery house lookup error:", houseErr.code);
    return { ok: false, reason: "server_error" };
  }

  if (!houseRaw || typeof houseRaw !== "object" || Array.isArray(houseRaw)) {
    return { ok: false, reason: "not_found" };
  }

  const house = houseRaw as Record<string, unknown>;
  const houseId = typeof house.id === "string" ? house.id : "";
  const status = typeof house.status === "string" ? house.status : "";
  const housePhone =
    typeof house.phone_number === "string" ? house.phone_number : null;
  const mahallHouseNumber =
    typeof house.mahall_house_number === "string"
      ? house.mahall_house_number
      : canonicalHouseNumber;

  if (!houseId || !ACTIVE_HOUSE_STATUSES.has(status) || housePhone !== phone) {
    return { ok: false, reason: "not_found" };
  }

  const { data: hhUser, error: hhErr } = await adminClient
    .from("household_users")
    .select("user_id, house_id")
    .eq("house_id", houseId)
    .maybeSingle();

  if (hhErr) {
    console.error("password-recovery household_users lookup error:", hhErr.code);
    return { ok: false, reason: "server_error" };
  }
  if (!hhUser || typeof hhUser.user_id !== "string") {
    return { ok: false, reason: "not_found" };
  }

  const { data: phoneIdentity, error: phoneIdErr } = await adminClient
    .from("user_phone_identities")
    .select("user_id, phone_number")
    .eq("user_id", hhUser.user_id)
    .maybeSingle();

  if (phoneIdErr) {
    console.error(
      "password-recovery user_phone_identities lookup error:",
      phoneIdErr.code,
    );
    return { ok: false, reason: "server_error" };
  }

  if (phoneIdentity && phoneIdentity.phone_number !== phone) {
    return { ok: false, reason: "not_found" };
  }

  const { data: authData, error: authErr } =
    await adminClient.auth.admin.getUserById(hhUser.user_id);
  if (authErr || !authData?.user) {
    return { ok: false, reason: "not_found" };
  }

  return {
    ok: true,
    account: {
      userId: hhUser.user_id,
      houseId,
      mahallHouseNumber,
      phoneNumber: phone,
      status,
    },
  };
}

export interface ActiveStaffMembership {
  id: string;
  userId: string;
  role: "committee" | "admin";
  phoneNumber: string | null;
  name: string | null;
}

export async function resolveActiveStaffMembership(
  adminClient: RecoveryAdminClient,
  userId: string,
): Promise<
  | { ok: true; staff: ActiveStaffMembership | null }
  | { ok: false }
> {
  const { data, error } = await adminClient
    .from("committee_members")
    .select("id, user_id, name, phone_number, role, is_active")
    .eq("user_id", userId)
    .maybeSingle();

  if (error) {
    console.error("password-recovery staff membership lookup error:", error.code);
    return { ok: false };
  }

  if (!data || data.is_active !== true) {
    return { ok: true, staff: null };
  }

  const role = typeof data.role === "string" ? data.role.trim() : "";
  if (role !== "committee" && role !== "admin") {
    return { ok: true, staff: null };
  }

  return {
    ok: true,
    staff: {
      id: String(data.id),
      userId: String(data.user_id),
      role,
      phoneNumber:
        typeof data.phone_number === "string" ? data.phone_number : null,
      name: typeof data.name === "string" ? data.name : null,
    },
  };
}

export async function resolveAuthenticatedResident(
  adminClient: RecoveryAdminClient,
  req: Request,
): Promise<
  | {
      ok: true;
      userId: string;
      userEmail: string | null;
      houseId: string;
      status: string;
    }
  | { ok: false; response: Response }
> {
  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) {
    return {
      ok: false,
      response: jsonErr("Missing or malformed Authorization header", 401),
    };
  }
  const jwt = authHeader.slice(7).trim();
  if (!jwt) {
    return {
      ok: false,
      response: jsonErr("Missing or malformed Authorization header", 401),
    };
  }

  const { data: authData, error: authErr } = await adminClient.auth.getUser(jwt);
  if (authErr || !authData?.user) {
    return {
      ok: false,
      response: jsonErr("Unauthorized: invalid or expired session", 401),
    };
  }

  const userId = authData.user.id;
  const userEmail =
    typeof authData.user.email === "string" && authData.user.email.trim().length > 0
      ? authData.user.email.trim()
      : null;
  const { data: hhUser, error: hhErr } = await adminClient
    .from("household_users")
    .select("user_id, house_id")
    .eq("user_id", userId)
    .maybeSingle();

  if (hhErr) {
    console.error("password-recovery auth household lookup:", hhErr.code);
    return {
      ok: false,
      response: jsonErr("Failed to verify household account", 500),
    };
  }
  if (!hhUser || typeof hhUser.house_id !== "string") {
    return {
      ok: false,
      response: jsonErr(
        "Forbidden: security questions are only available for household accounts",
        403,
      ),
    };
  }

  const { data: house, error: houseErr } = await adminClient
    .from("houses")
    .select("id, status")
    .eq("id", hhUser.house_id)
    .maybeSingle();

  if (houseErr) {
    console.error("password-recovery auth house lookup:", houseErr.code);
    return {
      ok: false,
      response: jsonErr("Failed to verify household status", 500),
    };
  }
  if (!house || !ACTIVE_HOUSE_STATUSES.has(String(house.status ?? ""))) {
    return {
      ok: false,
      response: jsonErr("Household account is not active", 403),
    };
  }

  return {
    ok: true,
    userId,
    userEmail,
    houseId: hhUser.house_id,
    status: String(house.status),
  };
}

export async function handlePasswordRecoveryRequest(
  req: Request,
  adminClient: RecoveryAdminClient,
  options: {
    remoteAddr?: { transport: string; hostname?: string } | null;
    nowMs?: number;
    verifyCurrentPassword?: (
      email: string,
      currentPassword: string,
    ) => Promise<{ ok: boolean; error?: string }>;
  } = {},
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return corsOk();
  }
  if (req.method !== "POST") {
    return jsonErr("Method not allowed", 405);
  }

  const nowMs = options.nowMs ?? Date.now();
  const nowIso = new Date(nowMs).toISOString();

  let body: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > 8192) {
      return jsonErr("Request payload exceeds maximum permitted size", 413);
    }
    const parsed: unknown = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonErr("Invalid JSON body", 400);
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonErr("Invalid JSON body", 400);
  }

  const action = typeof body.action === "string" ? body.action.trim() : "";
  if (!action) {
    return jsonErr("Missing 'action' field", 400);
  }

  // -------------------------------------------------------------------------
  // Authenticated Resident Actions
  // -------------------------------------------------------------------------
  if (action === "get_recovery_status") {
    const authRes = await resolveAuthenticatedResident(adminClient, req);
    if (!authRes.ok) return authRes.response;

    const staffRes = await resolveActiveStaffMembership(
      adminClient,
      authRes.userId,
    );
    if (!staffRes.ok) {
      return jsonErr("Failed to check recovery settings", 500);
    }

    if (staffRes.staff !== null) {
      return jsonOk({
        has_security_questions: false,
        updated_at: null,
        is_staff_account: true,
        staff_role: staffRes.staff.role,
      });
    }

    const { data: sqRow, error: sqErr } = await adminClient
      .from("household_security_questions")
      .select("user_id, updated_at")
      .eq("user_id", authRes.userId)
      .eq("house_id", authRes.houseId)
      .maybeSingle();

    if (sqErr) {
      console.error("get_recovery_status error:", sqErr.code);
      return jsonErr("Failed to check recovery settings", 500);
    }

    return jsonOk({
      has_security_questions: Boolean(sqRow),
      updated_at: sqRow?.updated_at ?? null,
      is_staff_account: false,
      staff_role: null,
    });
  }

  if (action === "save_security_questions") {
    const authRes = await resolveAuthenticatedResident(adminClient, req);
    if (!authRes.ok) return authRes.response;

    const staffRes = await resolveActiveStaffMembership(
      adminClient,
      authRes.userId,
    );
    if (!staffRes.ok) {
      return jsonErr("Failed to verify account recovery permissions", 500);
    }
    if (staffRes.staff !== null) {
      return jsonErr(
        "Security questions are disabled for committee and admin accounts.",
        403,
      );
    }

    const ans1 = validateSecurityAnswer(
      body.answer_1,
      `Security question 1 (${SECURITY_QUESTION_1})`,
    );
    if (!ans1.ok) return jsonErr(ans1.error, 400);

    const ans2 = validateSecurityAnswer(
      body.answer_2,
      `Security question 2 (${SECURITY_QUESTION_2})`,
    );
    if (!ans2.ok) return jsonErr(ans2.error, 400);

    const salt = generateSaltHex();
    const [answer1Hash, answer2Hash] = await Promise.all([
      hashSecret(ans1.normalized, salt),
      hashSecret(ans2.normalized, salt),
    ]);

    const { error: upsertErr } = await adminClient
      .from("household_security_questions")
      .upsert(
        {
          user_id: authRes.userId,
          house_id: authRes.houseId,
          answer_1_hash: answer1Hash,
          answer_2_hash: answer2Hash,
          salt,
          failed_attempts: 0,
          locked_until: null,
          updated_at: nowIso,
        },
        { onConflict: "user_id" },
      );

    if (upsertErr) {
      console.error("save_security_questions upsert error:", upsertErr.code);
      return jsonErr("Failed to save security questions", 500);
    }

    return jsonOk({
      success: true,
      has_security_questions: true,
      updated_at: nowIso,
    });
  }

  if (action === "change_password") {
    const authRes = await resolveAuthenticatedResident(adminClient, req);
    if (!authRes.ok) return authRes.response;

    if (!authRes.userEmail) {
      return jsonErr(
        "Cannot verify the current password for this household account.",
        401,
      );
    }

    const payloadRes = validateChangePasswordPayload(body);
    if (!payloadRes.ok) {
      return jsonErr(payloadRes.error, 400);
    }

    const changePwKeys = [
      {
        key: `change_password:${authRes.userId}`,
        maxFailures: CHANGE_PASSWORD_MAX_FAILURES,
      },
    ];

    const limitCheck = await checkLookupRateLimit(
      adminClient,
      changePwKeys,
      nowMs,
    );
    if (limitCheck.limited) {
      return jsonErr(
        "Too many incorrect current password attempts. Please wait 1 hour before trying again.",
        429,
        { "Retry-After": String(limitCheck.retryAfterSeconds) },
      );
    }

    if (!options.verifyCurrentPassword) {
      console.error("change_password: missing verifyCurrentPassword handler");
      return jsonErr("Password verification service unavailable.", 500);
    }

    const verifyRes = await options.verifyCurrentPassword(
      authRes.userEmail,
      payloadRes.currentPassword,
    );
    if (!verifyRes.ok) {
      if (verifyRes.error === "misconfigured") {
        return jsonErr("Server configuration error", 500);
      }
      const retryAfter = await recordLookupFailure(
        adminClient,
        changePwKeys,
        nowMs,
      );
      if (retryAfter !== null) {
        return jsonErr(
          "Too many incorrect current password attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }
      return jsonErr("Current password is incorrect.", 400);
    }

    const { error: pwErr } = await adminClient.auth.admin.updateUserById(
      authRes.userId,
      { password: payloadRes.newPassword },
    );
    if (pwErr) {
      console.error("change_password updateUserById:", pwErr.message);
      return jsonErr("Failed to update password. Please try again.", 500);
    }

    await Promise.all([
      adminClient
        .from("password_recovery_rate_limits")
        .delete()
        .eq("lookup_key", `change_password:${authRes.userId}`),
      adminClient
        .from("password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("house_id", authRes.houseId)
        .in("status", ["pending", "code_issued"]),
    ]);

    return jsonOk({ success: true });
  }

  // -------------------------------------------------------------------------
  // Unauthenticated Recovery Route Lookup (Silent Staff vs Resident Routing)
  // -------------------------------------------------------------------------
  if (action === "resolve_recovery_route") {
    const phoneRes = extractPhoneInput(body);
    if (!phoneRes.ok) {
      return jsonErr(phoneRes.error, 400);
    }
    const { phone } = phoneRes;
    const clientIp = extractTrustedClientIp(req, options.remoteAddr);
    const routeKeys: Array<{ key: string; maxFailures: number }> = [
      { key: `resolve_route:${phone}`, maxFailures: RESOLVE_ROUTE_MAX_PER_HOUR },
    ];
    if (clientIp) {
      routeKeys.push({
        key: `ip:${clientIp}`,
        maxFailures: RECOVERY_IP_MAX_FAILURES,
      });
    }

    const limitCheck = await checkLookupRateLimit(adminClient, routeKeys, nowMs);
    if (limitCheck.limited) {
      return jsonErr(
        "Too many recovery attempts. Please wait 1 hour before trying again.",
        429,
        { "Retry-After": String(limitCheck.retryAfterSeconds) },
      );
    }

    await recordLookupFailure(adminClient, routeKeys, nowMs);

    const { data: cmRow, error: cmErr } = await adminClient
      .from("committee_members")
      .select("id, user_id, phone_number, role, is_active")
      .eq("phone_number", phone)
      .maybeSingle();

    if (cmErr) {
      console.error("resolve_recovery_route lookup error:", cmErr.code);
      return jsonErr("Recovery service temporarily unavailable", 500);
    }

    const isActiveCommittee =
      cmRow !== null &&
      cmRow.is_active === true &&
      cmRow.role === "committee";

    return jsonOk({
      route: isActiveCommittee ? "committee" : "resident",
    });
  }

  // -------------------------------------------------------------------------
  // Unauthenticated Staff (Non-Admin Committee Member) Recovery Actions
  // -------------------------------------------------------------------------
  if (action === "request_staff_reset") {
    const phoneRes = extractPhoneInput(body);
    if (!phoneRes.ok) {
      return jsonErr(phoneRes.error, 400);
    }
    const { phone } = phoneRes;
    const clientIp = extractTrustedClientIp(req, options.remoteAddr);
    const reqKeys: Array<{ key: string; maxFailures: number }> = [
      { key: `staff_req:${phone}`, maxFailures: STAFF_RESET_REQUEST_MAX_PER_HOUR },
    ];
    if (clientIp) {
      reqKeys.push({ key: `ip:${clientIp}`, maxFailures: RECOVERY_IP_MAX_FAILURES });
    }

    const limitCheck = await checkLookupRateLimit(adminClient, reqKeys, nowMs);
    if (limitCheck.limited) {
      return jsonErr(
        "Too many reset requests. Please wait 1 hour before trying again.",
        429,
        { "Retry-After": String(limitCheck.retryAfterSeconds) },
      );
    }

    // Record request so after 5 requests within an hour, subsequent requests return 429
    await recordLookupFailure(adminClient, reqKeys, nowMs);

    const { data: cmRow, error: cmErr } = await adminClient
      .from("committee_members")
      .select("id, user_id, phone_number, role, is_active")
      .eq("phone_number", phone)
      .maybeSingle();

    if (cmErr) {
      console.error("request_staff_reset lookup error:", cmErr.code);
      return jsonErr("Recovery service temporarily unavailable", 500);
    }

    if (cmRow && cmRow.is_active === true && cmRow.role === "committee") {
      // Expire any stale issued codes cleanly
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("user_id", cmRow.user_id)
        .eq("status", "code_issued")
        .lte("code_expires_at", nowIso);

      const { data: existingStaffReq, error: existingErr } = await adminClient
        .from("staff_password_reset_requests")
        .select("id, status, code_expires_at")
        .eq("user_id", cmRow.user_id)
        .in("status", ["pending", "code_issued"])
        .maybeSingle();

      if (existingErr) {
        console.error("request_staff_reset existing check:", existingErr.code);
        return jsonErr("Recovery service temporarily unavailable", 500);
      }

      if (!existingStaffReq) {
        const { error: insertErr } = await adminClient
          .from("staff_password_reset_requests")
          .insert({
            user_id: cmRow.user_id,
            committee_member_id: cmRow.id,
            status: "pending",
            requested_at: nowIso,
            updated_at: nowIso,
          });

        if (insertErr && insertErr.code !== "23505") {
          console.error("request_staff_reset insert error:", insertErr.code);
          return jsonErr("Failed to record reset request", 500);
        }
      }
    }

    return jsonOk({
      success: true,
      message: STAFF_RESET_NEUTRAL_MESSAGE,
    });
  }

  if (action === "reset_staff_with_admin_code") {
    const phoneRes = extractPhoneInput(body);
    if (!phoneRes.ok) {
      return jsonErr(phoneRes.error, 400);
    }
    const codeRes = validateSixDigitCode(body.code ?? body.reset_code);
    if (!codeRes.ok) {
      return jsonErr(codeRes.error, 400);
    }
    const pwRes = validateResidentPassword(body.new_password);
    if (!pwRes.ok) {
      return jsonErr(pwRes.error, 400);
    }

    const { phone } = phoneRes;
    const clientIp = extractTrustedClientIp(req, options.remoteAddr);
    const verifyKeys: Array<{ key: string; maxFailures: number }> = [
      { key: `staff_reset:${phone}`, maxFailures: STAFF_RESET_VERIFY_MAX_FAILURES },
    ];
    if (clientIp) {
      verifyKeys.push({ key: `ip:${clientIp}`, maxFailures: RECOVERY_IP_MAX_FAILURES });
    }

    const limitCheck = await checkLookupRateLimit(adminClient, verifyKeys, nowMs);
    if (limitCheck.limited) {
      return jsonErr(
        "Too many failed reset attempts. Please wait 1 hour before trying again.",
        429,
        { "Retry-After": String(limitCheck.retryAfterSeconds) },
      );
    }

    const { data: cmRow, error: cmErr } = await adminClient
      .from("committee_members")
      .select("id, user_id, phone_number, role, is_active")
      .eq("phone_number", phone)
      .maybeSingle();

    if (cmErr) {
      console.error("reset_staff_with_admin_code lookup error:", cmErr.code);
      return jsonErr("Failed to verify reset code", 500);
    }

    if (!cmRow) {
      const retryAfter = await recordLookupFailure(adminClient, verifyKeys, nowMs);
      if (retryAfter !== null) {
        return jsonErr(
          "Too many failed reset attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }
      return jsonErr(
        "Invalid or expired reset code, or no eligible active committee account matches this mobile number.",
        400,
      );
    }

    if (cmRow.is_active !== true || cmRow.role !== "committee") {
      // Auto-cancel any leftover active request if user is Admin or deactivated
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("user_id", cmRow.user_id)
        .in("status", ["pending", "code_issued"]);

      const retryAfter = await recordLookupFailure(adminClient, verifyKeys, nowMs);
      if (retryAfter !== null) {
        return jsonErr(
          "Too many failed reset attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }
      return jsonErr(
        "This account is not eligible for committee password reset. Please contact an Admin.",
        403,
      );
    }

    const { data: activeStaffReq, error: reqErr } = await adminClient
      .from("staff_password_reset_requests")
      .select("id, status, code_hash, code_salt, code_expires_at, code_attempts")
      .eq("user_id", cmRow.user_id)
      .in("status", ["pending", "code_issued"])
      .maybeSingle();

    if (reqErr) {
      console.error("reset_staff_with_admin_code request error:", reqErr.code);
      return jsonErr("Failed to verify reset code", 500);
    }

    if (!activeStaffReq || activeStaffReq.status !== "code_issued") {
      const retryAfter = await recordLookupFailure(adminClient, verifyKeys, nowMs);
      if (retryAfter !== null) {
        return jsonErr(
          "Too many failed reset attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }
      return jsonErr(
        activeStaffReq?.status === "pending"
          ? "Your password reset request is awaiting an Admin-issued 6-digit code."
          : "No active Admin reset code was found for this committee account. Please request a reset code first.",
        400,
      );
    }

    if (
      !activeStaffReq.code_expires_at ||
      Date.parse(String(activeStaffReq.code_expires_at)) <= nowMs
    ) {
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("id", activeStaffReq.id)
        .eq("status", "code_issued");

      const retryAfter = await recordLookupFailure(adminClient, verifyKeys, nowMs);
      if (retryAfter !== null) {
        return jsonErr(
          "Too many failed reset attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }
      return jsonErr(
        "Your 6-digit Admin reset code has expired. Please request a new code from an Admin.",
        400,
      );
    }

    const currentAttempts = Number(activeStaffReq.code_attempts ?? 0);
    if (currentAttempts >= COMMITTEE_CODE_MAX_ATTEMPTS) {
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("id", activeStaffReq.id)
        .eq("status", "code_issued");

      return jsonErr(
        "Maximum reset code attempts exceeded. Please request a new reset code from an Admin.",
        429,
      );
    }

    const codeMatches = await verifySecret(
      codeRes.value,
      String(activeStaffReq.code_salt ?? ""),
      String(activeStaffReq.code_hash ?? ""),
    );

    if (!codeMatches) {
      const nextAttempts = currentAttempts + 1;
      if (nextAttempts >= COMMITTEE_CODE_MAX_ATTEMPTS) {
        await adminClient
          .from("staff_password_reset_requests")
          .update({
            status: "expired",
            code_attempts: nextAttempts,
            code_hash: null,
            code_salt: null,
            updated_at: nowIso,
          })
          .eq("id", activeStaffReq.id)
          .eq("status", "code_issued");

        await recordLookupFailure(adminClient, verifyKeys, nowMs);
        return jsonErr(
          "Too many incorrect reset code attempts. This code has expired; please request a new code from an Admin.",
          429,
        );
      }

      await adminClient
        .from("staff_password_reset_requests")
        .update({
          code_attempts: nextAttempts,
          updated_at: nowIso,
        })
        .eq("id", activeStaffReq.id)
        .eq("status", "code_issued");

      const retryAfter = await recordLookupFailure(adminClient, verifyKeys, nowMs);
      if (retryAfter !== null) {
        return jsonErr(
          "Too many failed reset attempts. Please wait 1 hour before trying again.",
          429,
          { "Retry-After": String(retryAfter) },
        );
      }

      const remaining = COMMITTEE_CODE_MAX_ATTEMPTS - nextAttempts;
      return jsonErr(
        `Incorrect 6-digit reset code. ${remaining} attempt(s) remaining.`,
        400,
        {},
        { remaining_attempts: remaining },
      );
    }

    const { error: pwErr } = await adminClient.auth.admin.updateUserById(
      cmRow.user_id,
      { password: pwRes.value },
    );
    if (pwErr) {
      console.error("reset_staff_with_admin_code updateUserById:", pwErr.message);
      return jsonErr("Failed to update password. Please try again.", 500);
    }

    await Promise.all([
      adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "completed",
          completed_at: nowIso,
          updated_at: nowIso,
          code_hash: null,
          code_salt: null,
        })
        .eq("id", activeStaffReq.id),
      adminClient
        .from("password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("user_id", cmRow.user_id)
        .in("status", ["pending", "code_issued"]),
      adminClient
        .from("password_recovery_rate_limits")
        .delete()
        .in("lookup_key", [`staff_reset:${phone}`, `staff_req:${phone}`]),
    ]);

    return jsonOk({ success: true });
  }

  // -------------------------------------------------------------------------
  // Unauthenticated Resident Recovery Actions
  // -------------------------------------------------------------------------
  if (
    action !== "check_account_recovery" &&
    action !== "reset_with_security_questions" &&
    action !== "request_committee_reset" &&
    action !== "reset_with_committee_code"
  ) {
    return jsonErr(
      `Unknown action '${action}'. Valid: get_recovery_status | save_security_questions | change_password | resolve_recovery_route | request_staff_reset | reset_staff_with_admin_code | check_account_recovery | reset_with_security_questions | request_committee_reset | reset_with_committee_code`,
      400,
    );
  }

  const inputRes = extractPhoneAndHouseInputs(body);
  if (!inputRes.ok) {
    return jsonErr(inputRes.error, 400);
  }
  const { phone, houseNumber } = inputRes;

  const clientIp = extractTrustedClientIp(req, options.remoteAddr);
  const lookupKeys = buildLookupKeys(phone, houseNumber, clientIp);

  const limitCheck = await checkLookupRateLimit(adminClient, lookupKeys, nowMs);
  if (limitCheck.limited) {
    return jsonErr(
      "Too many failed recovery attempts. Please wait 1 hour before trying again.",
      429,
      { "Retry-After": String(limitCheck.retryAfterSeconds) },
    );
  }

  const accountRes = await resolveActiveHouseholdForRecovery(
    adminClient,
    phone,
    houseNumber,
  );
  if (!accountRes.ok) {
    if (accountRes.reason === "server_error") {
      return jsonErr("Recovery service temporarily unavailable", 500);
    }
    const retryAfter = await recordLookupFailure(adminClient, lookupKeys, nowMs);
    if (retryAfter !== null) {
      return jsonErr(
        "Too many failed recovery attempts. Please wait 1 hour before trying again.",
        429,
        { "Retry-After": String(retryAfter) },
      );
    }
    return jsonErr(GENERIC_RECOVERY_NOT_FOUND_MESSAGE, 404);
  }

  await clearPhoneHouseRateLimits(adminClient, phone, houseNumber);
  const { account } = accountRes;

  const staffCheck = await resolveActiveStaffMembership(
    adminClient,
    account.userId,
  );
  if (!staffCheck.ok) {
    return jsonErr("Recovery service temporarily unavailable", 500);
  }
  if (staffCheck.staff !== null) {
    return jsonErr(STAFF_ROLE_CEILING_MESSAGE, 403);
  }

  if (action === "check_account_recovery") {
    const [{ data: sqRow, error: sqErr }, { data: activeReq, error: reqErr }] =
      await Promise.all([
        adminClient
          .from("household_security_questions")
          .select("user_id, locked_until")
          .eq("user_id", account.userId)
          .eq("house_id", account.houseId)
          .maybeSingle(),
        adminClient
          .from("password_reset_requests")
          .select("id, status, code_expires_at, requested_at")
          .eq("house_id", account.houseId)
          .in("status", ["pending", "code_issued"])
          .maybeSingle(),
      ]);

    if (sqErr || reqErr) {
      console.error(
        "check_account_recovery lookup error:",
        sqErr?.code ?? reqErr?.code,
      );
      return jsonErr("Failed to check account recovery options", 500);
    }

    let currentActiveReq = activeReq;
    if (
      currentActiveReq &&
      currentActiveReq.status === "code_issued" &&
      currentActiveReq.code_expires_at &&
      Date.parse(String(currentActiveReq.code_expires_at)) <= nowMs
    ) {
      await adminClient
        .from("password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("id", currentActiveReq.id)
        .eq("status", "code_issued");
      currentActiveReq = null;
    }

    return jsonOk({
      can_use_security_questions: Boolean(sqRow),
      has_active_request: Boolean(currentActiveReq),
      active_request_status: currentActiveReq?.status ?? null,
      code_expires_at: currentActiveReq?.code_expires_at ?? null,
    });
  }

  if (action === "reset_with_security_questions") {
    const ans1 = validateSecurityAnswer(
      body.answer_1,
      `Security question 1 (${SECURITY_QUESTION_1})`,
    );
    if (!ans1.ok) return jsonErr(ans1.error, 400);

    const ans2 = validateSecurityAnswer(
      body.answer_2,
      `Security question 2 (${SECURITY_QUESTION_2})`,
    );
    if (!ans2.ok) return jsonErr(ans2.error, 400);

    const pwRes = validateResidentPassword(body.new_password);
    if (!pwRes.ok) return jsonErr(pwRes.error, 400);

    const { data: sqRow, error: sqErr } = await adminClient
      .from("household_security_questions")
      .select("user_id, house_id, answer_1_hash, answer_2_hash, salt, failed_attempts, locked_until")
      .eq("user_id", account.userId)
      .eq("house_id", account.houseId)
      .maybeSingle();

    if (sqErr) {
      console.error("reset_with_security_questions fetch error:", sqErr.code);
      return jsonErr("Failed to verify security questions", 500);
    }
    if (!sqRow) {
      return jsonErr(
        "Security questions are not set up for this household. Please request a reset code from the Mahall Committee.",
        400,
      );
    }

    if (sqRow.locked_until && Date.parse(String(sqRow.locked_until)) > nowMs) {
      const retrySeconds = Math.max(
        1,
        Math.ceil((Date.parse(String(sqRow.locked_until)) - nowMs) / 1000),
      );
      return jsonErr(
        "Too many incorrect security answers. Please wait 1 hour or request a committee reset code.",
        429,
        { "Retry-After": String(retrySeconds) },
      );
    }

    const [ok1, ok2] = await Promise.all([
      verifySecret(ans1.normalized, String(sqRow.salt), String(sqRow.answer_1_hash)),
      verifySecret(ans2.normalized, String(sqRow.salt), String(sqRow.answer_2_hash)),
    ]);

    if (!ok1 || !ok2) {
      const nextFailure = evaluateNextQuestionFailureState(
        Number(sqRow.failed_attempts ?? 0),
        sqRow.locked_until ? String(sqRow.locked_until) : null,
        nowMs,
      );

      await adminClient
        .from("household_security_questions")
        .update({
          failed_attempts: nextFailure.failed_attempts,
          locked_until: nextFailure.locked_until,
          updated_at: nowIso,
        })
        .eq("user_id", account.userId);

      if (nextFailure.isLocked && nextFailure.locked_until) {
        const retrySeconds = Math.max(
          1,
          Math.ceil((Date.parse(nextFailure.locked_until) - nowMs) / 1000),
        );
        return jsonErr(
          "Too many incorrect security answers. Account security questions locked for 1 hour. You can also request a committee reset code.",
          429,
          { "Retry-After": String(retrySeconds) },
        );
      }

      const remaining = Math.max(
        0,
        SECURITY_QUESTIONS_MAX_FAILURES - nextFailure.failed_attempts,
      );
      return jsonErr(
        `Incorrect security question answers. ${remaining} attempt(s) remaining before temporary lockout.`,
        400,
        {},
        { remaining_attempts: remaining },
      );
    }

    const { error: pwErr } = await adminClient.auth.admin.updateUserById(
      account.userId,
      { password: pwRes.value },
    );
    if (pwErr) {
      console.error("reset_with_security_questions updateUserById:", pwErr.message);
      return jsonErr("Failed to update password. Please try again.", 500);
    }

    await Promise.all([
      adminClient
        .from("household_security_questions")
        .update({
          failed_attempts: 0,
          locked_until: null,
          updated_at: nowIso,
        })
        .eq("user_id", account.userId),
      adminClient
        .from("password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("house_id", account.houseId)
        .in("status", ["pending", "code_issued"]),
    ]);

    return jsonOk({ success: true });
  }

  if (action === "request_committee_reset") {
    const { data: existingReq, error: existingErr } = await adminClient
      .from("password_reset_requests")
      .select("id, status, requested_at, code_expires_at")
      .eq("house_id", account.houseId)
      .in("status", ["pending", "code_issued"])
      .maybeSingle();

    if (existingErr) {
      console.error("request_committee_reset check error:", existingErr.code);
      return jsonErr("Failed to create password reset request", 500);
    }

    if (existingReq) {
      if (
        existingReq.status === "code_issued" &&
        existingReq.code_expires_at &&
        Date.parse(String(existingReq.code_expires_at)) <= nowMs
      ) {
        await adminClient
          .from("password_reset_requests")
          .update({
            status: "expired",
            code_hash: null,
            code_salt: null,
            updated_at: nowIso,
          })
          .eq("id", existingReq.id)
          .eq("status", "code_issued");
      } else {
        return jsonOk({
          success: true,
          request_id: existingReq.id,
          status: existingReq.status,
          requested_at: existingReq.requested_at,
          code_expires_at: existingReq.code_expires_at ?? null,
          already_exists: true,
        });
      }
    }

    const { data: insertedReq, error: insertErr } = await adminClient
      .from("password_reset_requests")
      .insert({
        user_id: account.userId,
        house_id: account.houseId,
        status: "pending",
        requested_at: nowIso,
        updated_at: nowIso,
      })
      .select("id, status, requested_at, code_expires_at")
      .single();

    if (insertErr) {
      if (insertErr.code === "23505") {
        const { data: racedReq } = await adminClient
          .from("password_reset_requests")
          .select("id, status, requested_at, code_expires_at")
          .eq("house_id", account.houseId)
          .in("status", ["pending", "code_issued"])
          .maybeSingle();

        if (racedReq) {
          return jsonOk({
            success: true,
            request_id: racedReq.id,
            status: racedReq.status,
            requested_at: racedReq.requested_at,
            code_expires_at: racedReq.code_expires_at ?? null,
            already_exists: true,
          });
        }
      }

      console.error("request_committee_reset insert error:", insertErr.code);
      return jsonErr("Failed to submit password reset request", 500);
    }

    return jsonOk({
      success: true,
      request_id: insertedReq.id,
      status: insertedReq.status,
      requested_at: insertedReq.requested_at,
      code_expires_at: insertedReq.code_expires_at ?? null,
      already_exists: false,
    });
  }

  // reset_with_committee_code
  const codeRes = validateSixDigitCode(body.code ?? body.reset_code);
  if (!codeRes.ok) return jsonErr(codeRes.error, 400);

  const pwRes = validateResidentPassword(body.new_password);
  if (!pwRes.ok) return jsonErr(pwRes.error, 400);

  const { data: activeReq, error: reqErr } = await adminClient
    .from("password_reset_requests")
    .select("id, status, code_hash, code_salt, code_expires_at, code_attempts")
    .eq("house_id", account.houseId)
    .in("status", ["pending", "code_issued"])
    .maybeSingle();

  if (reqErr) {
    console.error("reset_with_committee_code lookup error:", reqErr.code);
    return jsonErr("Failed to verify reset code", 500);
  }
  if (!activeReq) {
    return jsonErr(
      "No active committee password reset code was found for this household. Please request a reset code first.",
      400,
    );
  }
  if (activeReq.status !== "code_issued") {
    return jsonErr(
      "Your password reset request is still pending committee approval. Please wait for the 6-digit code from a committee member.",
      400,
    );
  }
  if (
    !activeReq.code_expires_at ||
    Date.parse(String(activeReq.code_expires_at)) <= nowMs
  ) {
    await adminClient
      .from("password_reset_requests")
      .update({
        status: "expired",
        code_hash: null,
        code_salt: null,
        updated_at: nowIso,
      })
      .eq("id", activeReq.id)
      .eq("status", "code_issued");

    return jsonErr(
      "Your 6-digit reset code has expired. Please request a new code from the Mahall Committee.",
      400,
    );
  }

  const currentAttempts = Number(activeReq.code_attempts ?? 0);
  if (currentAttempts >= COMMITTEE_CODE_MAX_ATTEMPTS) {
    await adminClient
      .from("password_reset_requests")
      .update({
        status: "expired",
        code_hash: null,
        code_salt: null,
        updated_at: nowIso,
      })
      .eq("id", activeReq.id)
      .eq("status", "code_issued");

    return jsonErr(
      "Maximum reset code attempts exceeded. Please request a new reset code from the Mahall Committee.",
      429,
    );
  }

  const codeMatches = await verifySecret(
    codeRes.value,
    String(activeReq.code_salt ?? ""),
    String(activeReq.code_hash ?? ""),
  );

  if (!codeMatches) {
    const nextAttempts = currentAttempts + 1;
    if (nextAttempts >= COMMITTEE_CODE_MAX_ATTEMPTS) {
      await adminClient
        .from("password_reset_requests")
        .update({
          status: "expired",
          code_attempts: nextAttempts,
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("id", activeReq.id)
        .eq("status", "code_issued");

      return jsonErr(
        "Too many incorrect reset code attempts. This code has expired; please request a new code from the Mahall Committee.",
        429,
      );
    }

    await adminClient
      .from("password_reset_requests")
      .update({
        code_attempts: nextAttempts,
        updated_at: nowIso,
      })
      .eq("id", activeReq.id)
      .eq("status", "code_issued");

    const remaining = COMMITTEE_CODE_MAX_ATTEMPTS - nextAttempts;
    return jsonErr(
      `Incorrect 6-digit reset code. ${remaining} attempt(s) remaining.`,
      400,
      {},
      { remaining_attempts: remaining },
    );
  }

  const { error: pwErr } = await adminClient.auth.admin.updateUserById(
    account.userId,
    { password: pwRes.value },
  );
  if (pwErr) {
    console.error("reset_with_committee_code updateUserById:", pwErr.message);
    return jsonErr("Failed to update password. Please try again.", 500);
  }

  await Promise.all([
    adminClient
      .from("password_reset_requests")
      .update({
        status: "completed",
        completed_at: nowIso,
        updated_at: nowIso,
        code_hash: null,
        code_salt: null,
      })
      .eq("id", activeReq.id),
    adminClient
      .from("household_security_questions")
      .update({
        failed_attempts: 0,
        locked_until: null,
        updated_at: nowIso,
      })
      .eq("user_id", account.userId),
  ]);

  return jsonOk({ success: true });
}
