// manage-committee-members/index.ts
// Supabase Edge Function — Committee Member / Admin management
//
// All actions require a valid Supabase Auth Bearer token (staff/admin only).
// The service-role key is read from a secret env var and NEVER exposed to the Flutter client or any frontend code.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  generateSaltHex,
  generateSixDigitResetCode,
  hashSecret,
} from "../_shared/password_recovery_crypto.ts";
import {
  handleListCommitteeActivityLogs,
  recordCommitteeActivity,
} from "./activity_log.ts";
import {
  ADDITIONAL_BOOLEAN_FIELDS,
  type AdminClientForHeadTransfer,
  ALLOWED_BLOOD_GROUPS,
  ALLOWED_EDUCATION_STATUSES,
  ALLOWED_GENDERS,
  ALLOWED_MARITAL_STATUSES,
  ALLOWED_UNMARRIED_AFTER_30_OPTIONS,
  applyStaffOccupationUpdateRules,
  applyUnmarriedAfter30MaritalRule,
  DESIGNATION_ERROR_CODES,
  designationError,
  handleTransferHouseholdHeadAction,
  HEALTH_BOOLEAN_FIELDS,
  isBlankOrNilEducation,
  mapDesignationRpcError,
  mapLegacyMemberInsertRpcError,
  mapStaffMemberDeleteRpcError,
  normalizeEducationTextValue,
  normalizeOccupationTextValue,
  parseOptionalEducationStatus,
  parseOptionalOccupationDetails,
  parseOptionalTrimmedText,
  parseOptionalTriStateBoolean,
  parseOptionalUnmarriedAfter30,
  resolveAuthorizedStaffCaller,
  validateAndSanitizeLegacyMemberPayload,
} from "./head_transfer.ts";

// --- CORS -------------------------------------------------------------------
const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function corsOk(): Response {
  return new Response(null, { status: 204, headers: CORS_HEADERS });
}

// --- Response helpers -------------------------------------------------------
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
  extraFields: Record<string, unknown> = {},
): Response {
  return new Response(JSON.stringify({ ...extraFields, error: message }), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Cache-Control": "no-store",
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

function mapHouseholdMutationRpcError(
  actionLabel: string,
  fallbackMessage: string,
  rpcErr: { code?: string | null; message?: string | null },
): Response {
  const code =
    typeof rpcErr.code === "string" ? rpcErr.code.trim().toUpperCase() : "";
  console.error(`${actionLabel}:`, code || "unknown", rpcErr.message ?? "");

  if (code === "P0002") {
    return jsonErr("Household not found", 404);
  }
  if (code === "40001") {
    return jsonErr(
      "The household encountered a concurrent change while this request was being processed. Please refresh and try again.",
      409,
      {},
      { retryable: true },
    );
  }
  if (code === "23503") {
    return jsonErr(
      "The referenced account or record is still linked, so the operation cannot safely complete.",
      409,
    );
  }
  if (code === "40P01") {
    return jsonErr(
      "The operation encountered temporary database contention and was not completed. Please try again.",
      409,
      {},
      { retryable: true },
    );
  }
  return jsonErr(fallbackMessage, 500);
}

const ALLOWED_UPDATE_MEMBER_TOP_KEYS = new Set([
  "action",
  "house_id",
  "member_id",
  "expected_row_version",
  "updates",
]);

const ALLOWED_DELETE_MEMBER_TOP_KEYS = new Set([
  "action",
  "house_id",
  "member_id",
  "expected_row_version",
]);

const ALLOWED_UPDATE_MEMBER_FIELDS = new Set([
  "full_name",
  "gender",
  "date_of_birth",
  "age",
  "relation",
  "marital_status",
  "unmarried_after_30",
  "education",
  "education_details",
  "education_status",
  "occupation",
  "occupation_details",
  "madrasa_education",
  ...HEALTH_BOOLEAN_FIELDS,
  "other_health_condition_details",
  ...ADDITIONAL_BOOLEAN_FIELDS,
  "blood_group",
  "remarks",
]);

const UPDATE_MEMBER_TEXT_MAX_LENGTHS: Record<string, number> = {
  full_name: 150,
  relation: 100,
  education: 300,
  education_details: 100,
  education_status: 40,
  occupation: 300,
  occupation_details: 100,
  madrasa_education: 300,
  other_health_condition_details: 500,
  remarks: 1000,
};

function getTodayIsoInIndiaForMember(): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Kolkata",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
}

function normalizeOptionalMemberText(
  value: unknown,
  field: string,
  maxLength: number,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (value === null) {
    return { ok: true, value: null };
  }
  if (typeof value !== "string") {
    return { ok: false, error: `'${field}' must be a string or null` };
  }
  const trimmed = value.trim();
  if (!trimmed) {
    return { ok: true, value: null };
  }
  if (trimmed.length > maxLength) {
    return {
      ok: false,
      error: `'${field}' must not exceed ${maxLength} characters`,
    };
  }
  return { ok: true, value: trimmed };
}

function sanitizeStaffMemberUpdates(
  rawUpdates: unknown,
): { ok: true; updates: Record<string, unknown> } | { ok: false; error: string } {
  if (
    rawUpdates === null ||
    typeof rawUpdates !== "object" ||
    Array.isArray(rawUpdates)
  ) {
    return { ok: false, error: "'updates' must be a JSON object" };
  }

  const record = rawUpdates as Record<string, unknown>;
  const keys = Object.keys(record);
  if (keys.length === 0) {
    return { ok: false, error: "'updates' must include at least one field" };
  }

  const sanitized: Record<string, unknown> = {};
  const allowedBooleanSet = new Set<string>([
    ...HEALTH_BOOLEAN_FIELDS,
    ...ADDITIONAL_BOOLEAN_FIELDS,
  ]);

  for (const key of keys) {
    if (!ALLOWED_UPDATE_MEMBER_FIELDS.has(key)) {
      return {
        ok: false,
        error: `Field '${key}' is protected or cannot be edited`,
      };
    }

    const val = record[key];

    if (key === "gender") {
      const parsed = normalizeOptionalMemberText(val, "gender", 20);
      if (!parsed.ok) return parsed;
      if (
        parsed.value !== null &&
        !(ALLOWED_GENDERS as readonly string[]).includes(parsed.value)
      ) {
        return {
          ok: false,
          error: "'gender' must be Male, Female, Other, or null",
        };
      }
      sanitized.gender = parsed.value;
      continue;
    }

    if (key === "marital_status") {
      const parsed = normalizeOptionalMemberText(val, "marital_status", 30);
      if (!parsed.ok) return parsed;
      if (
        parsed.value !== null &&
        !(ALLOWED_MARITAL_STATUSES as readonly string[]).includes(parsed.value)
      ) {
        return {
          ok: false,
          error: "'marital_status' is invalid",
        };
      }
      sanitized.marital_status = parsed.value;
      continue;
    }

    if (key === "unmarried_after_30") {
      const parsed = parseOptionalUnmarriedAfter30(val);
      if (!parsed.ok) return parsed;
      sanitized.unmarried_after_30 = parsed.value;
      continue;
    }

    if (key === "blood_group") {
      const parsed = normalizeOptionalMemberText(val, "blood_group", 10);
      if (!parsed.ok) return parsed;
      if (
        parsed.value !== null &&
        !(ALLOWED_BLOOD_GROUPS as readonly string[]).includes(parsed.value)
      ) {
        return {
          ok: false,
          error: "'blood_group' is invalid",
        };
      }
      sanitized.blood_group = parsed.value;
      continue;
    }

    if (key === "relation") {
      const parsed = normalizeOptionalMemberText(
        val,
        "relation",
        UPDATE_MEMBER_TEXT_MAX_LENGTHS.relation,
      );
      if (!parsed.ok) return parsed;
      if (parsed.value !== null) {
        const lower = parsed.value.toLowerCase();
        if (lower === "hea") {
          return {
            ok: false,
            error:
              'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.',
          };
        }
        sanitized.relation = lower === "head" ? "Head" : parsed.value;
      } else {
        sanitized.relation = null;
      }
      continue;
    }

    if (key === "date_of_birth") {
      const parsed = normalizeOptionalMemberText(val, "date_of_birth", 20);
      if (!parsed.ok) return parsed;
      if (parsed.value === null) {
        sanitized.date_of_birth = null;
        continue;
      }
      const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(parsed.value);
      if (!match) {
        return { ok: false, error: "'date_of_birth' must be YYYY-MM-DD" };
      }
      const year = Number(match[1]);
      const month = Number(match[2]);
      const day = Number(match[3]);
      const checkDate = new Date(Date.UTC(year, month - 1, day));
      if (
        checkDate.getUTCFullYear() !== year ||
        checkDate.getUTCMonth() !== month - 1 ||
        checkDate.getUTCDate() !== day
      ) {
        return { ok: false, error: "'date_of_birth' is not a valid date" };
      }
      const todayIso = getTodayIsoInIndiaForMember();
      if (parsed.value > todayIso) {
        return { ok: false, error: "Date of birth cannot be in the future" };
      }
      const [todayY, todayM, todayD] = todayIso.split("-").map(Number);
      let calcAge = todayY - year;
      if (todayM < month || (todayM === month && todayD < day)) {
        calcAge -= 1;
      }
      if (calcAge < 0 || calcAge > 130) {
        return {
          ok: false,
          error: "Age derived from date of birth must be from 0 to 130",
        };
      }
      sanitized.date_of_birth = parsed.value;
      continue;
    }

    if (key === "age") {
      if (val === null) {
        sanitized.age = null;
        continue;
      }
      if (
        typeof val === "number" &&
        Number.isSafeInteger(val) &&
        val >= 0 &&
        val <= 130
      ) {
        sanitized.age = val;
        continue;
      }
      return {
        ok: false,
        error: "'age' must be a whole number from 0 to 130 or null",
      };
    }

    if (key === "education") {
      const parsed = normalizeEducationTextValue(
        val,
        UPDATE_MEMBER_TEXT_MAX_LENGTHS.education,
      );
      if (!parsed.ok) return parsed;
      sanitized.education = parsed.value;
      continue;
    }

    if (key === "education_details") {
      const parsed = normalizeOptionalMemberText(
        val,
        "education_details",
        UPDATE_MEMBER_TEXT_MAX_LENGTHS.education_details,
      );
      if (!parsed.ok) return parsed;
      sanitized.education_details = parsed.value;
      continue;
    }

    if (key === "education_status") {
      const parsed = parseOptionalEducationStatus(val);
      if (!parsed.ok) return parsed;
      sanitized.education_status = parsed.value;
      continue;
    }

    if (key === "occupation") {
      const parsed = normalizeOccupationTextValue(
        val,
        UPDATE_MEMBER_TEXT_MAX_LENGTHS.occupation,
      );
      if (!parsed.ok) return parsed;
      sanitized.occupation = parsed.value;
      continue;
    }

    if (key === "occupation_details") {
      const parsed = parseOptionalOccupationDetails(
        val,
        UPDATE_MEMBER_TEXT_MAX_LENGTHS.occupation_details,
      );
      if (!parsed.ok) return parsed;
      sanitized.occupation_details = parsed.value;
      continue;
    }

    if (allowedBooleanSet.has(key)) {
      if (val !== null && typeof val !== "boolean") {
        return { ok: false, error: `'${key}' must be a boolean or null` };
      }
      sanitized[key] = val;
      continue;
    }

    const maxLen = UPDATE_MEMBER_TEXT_MAX_LENGTHS[key] ?? 300;
    const parsed = normalizeOptionalMemberText(val, key, maxLen);
    if (!parsed.ok) return parsed;
    sanitized[key] = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(sanitized, "has_other_health_condition")) {
    if (sanitized.has_other_health_condition === true) {
      if (
        Object.prototype.hasOwnProperty.call(
          sanitized,
          "other_health_condition_details",
        ) &&
        sanitized.other_health_condition_details === null
      ) {
        return {
          ok: false,
          error: "Please describe the other health condition when marked Yes",
        };
      }
    } else {
      sanitized.other_health_condition_details = null;
    }
  }

  if (
    Object.prototype.hasOwnProperty.call(sanitized, "education") &&
    isBlankOrNilEducation(sanitized.education)
  ) {
    sanitized.education_status = null;
    sanitized.education_details = null;
  } else if (
    sanitized.education === "Others" &&
    (typeof sanitized.education_details !== "string" ||
      sanitized.education_details.trim().length === 0)
  ) {
    return {
      ok: false,
      error: "Please specify education or course when Education is Others",
    };
  }

  if (Object.prototype.hasOwnProperty.call(sanitized, "marital_status")) {
    applyUnmarriedAfter30MaritalRule(sanitized);
  }

  return applyStaffOccupationUpdateRules(sanitized);
}

function mapStaffMemberUpdateRpcError(
  rpcErr: { code?: string | null; message?: string | null },
): Response {
  const code =
    typeof rpcErr.code === "string" ? rpcErr.code.trim().toUpperCase() : "";
  const msgLower =
    typeof rpcErr.message === "string" ? rpcErr.message.toLowerCase() : "";
  console.error("update_member rpc:", code || "unknown", rpcErr.message ?? "");

  if (code === "42501") {
    return jsonErr(
      "Forbidden: active Admin or Committee account required",
      403,
    );
  }
  if (code === "P0002") {
    return jsonErr("Household or member record not found", 404);
  }
  if (code === "40001") {
    return jsonErr(
      "This member record was modified elsewhere. Reload the latest data and try again.",
      409,
      {},
      { conflict: true, retryable: true },
    );
  }
  if (code === "23505") {
    return jsonErr(
      "Another member is already designated as Household Head. Change or transfer the current Head first.",
      409,
      {},
      { conflict: true, code: "DUPLICATE_HEAD" },
    );
  }
  if (code === "40P01") {
    return jsonErr(
      "The operation encountered temporary database contention and was not completed. Please try again.",
      409,
      {},
      { retryable: true },
    );
  }
  if (code === "P0004") {
    if (
      msgLower.includes("legacy incomplete head") ||
      msgLower.includes('("hea")')
    ) {
      return jsonErr(
        'A legacy incomplete Head ("hea") record must be designated or resolved before setting another Household Head.',
        409,
        {},
        { conflict: true, code: "LEGACY_HEAD_RESOLUTION_REQUIRED" },
      );
    }
    if (
      msgLower.includes("stored household ward conflicts") ||
      msgLower.includes("stored household locality conflicts")
    ) {
      return jsonErr(
        "Stored household ward or locality conflicts with the official house assignment. Reconcile House Details before setting Household Head.",
        409,
        {},
        { conflict: true, code: "WARD_LOCALITY_CONFLICT" },
      );
    }
    if (msgLower.includes("current household status")) {
      return jsonErr(
        "Household members cannot be edited in the current household status.",
        409,
        {},
        { conflict: true },
      );
    }
    return jsonErr(
      "Member update failed a household integrity precondition. Reload and try again.",
      409,
      {},
      { conflict: true },
    );
  }
  if (code === "22023") {
    if (msgLower.includes('"hea"')) {
      return jsonErr(
        'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.',
        400,
      );
    }
    if (msgLower.includes("other health condition")) {
      return jsonErr(
        "Please describe the other health condition when marked Yes.",
        400,
      );
    }
    if (msgLower.includes("full name is required for pending or approved")) {
      return jsonErr(
        "Member full name is required for pending or approved households.",
        400,
      );
    }
    if (msgLower.includes("household head full name is required")) {
      return jsonErr(
        "Household Head full name is required while House Details has a Head name.",
        400,
      );
    }
    if (msgLower.includes("gender (male, female, or other) is required")) {
      return jsonErr(
        "Member gender (Male, Female, or Other) is required for pending or approved households.",
        400,
      );
    }
    if (msgLower.includes("cannot be in the future")) {
      return jsonErr("Date of birth cannot be in the future.", 400);
    }
    if (msgLower.includes("date_of_birth must be yyyy-mm-dd")) {
      return jsonErr("Date of birth must be YYYY-MM-DD.", 400);
    }
    if (msgLower.includes("0 to 130")) {
      return jsonErr("Age must be a whole number from 0 to 130.", 400);
    }
    if (msgLower.includes("150 characters")) {
      return jsonErr("Full name must not exceed 150 characters.", 400);
    }
    if (msgLower.includes("relation must not exceed 100 characters")) {
      return jsonErr("Relation must not exceed 100 characters.", 400);
    }
    if (msgLower.includes("invalid education_status")) {
      return jsonErr(
        `Education status must be ${ALLOWED_EDUCATION_STATUSES.join(" or ")}.`,
        400,
      );
    }
    if (msgLower.includes("education must not exceed 300 characters")) {
      return jsonErr("Education must not exceed 300 characters.", 400);
    }
    if (msgLower.includes("specify the education or course")) {
      return jsonErr(
        "Please specify education or course when Education is Others.",
        400,
      );
    }
    if (msgLower.includes("education details must not exceed 100 characters")) {
      return jsonErr(
        "Class or course details must not exceed 100 characters.",
        400,
      );
    }
    if (msgLower.includes("occupation must not exceed 300 characters")) {
      return jsonErr("Occupation must not exceed 300 characters.", 400);
    }
    if (msgLower.includes("specify the occupation or job details")) {
      return jsonErr(
        "Please specify occupation details when Occupation is Others.",
        400,
      );
    }
    if (msgLower.includes("occupation details must not exceed 100 characters")) {
      return jsonErr(
        "Occupation details must not exceed 100 characters.",
        400,
      );
    }
    if (msgLower.includes("wants_competitive_exam_training")) {
      return jsonErr(
        "'wants_competitive_exam_training' must be a boolean or null.",
        400,
      );
    }
    if (msgLower.includes("unmarried_after_30")) {
      return jsonErr(
        `'unmarried_after_30' must be ${ALLOWED_UNMARRIED_AFTER_30_OPTIONS.join(", ")}, or null.`,
        400,
      );
    }
    return jsonErr("Invalid member update values provided.", 400);
  }
  if (code === "23514") {
    return jsonErr(
      "Member update did not satisfy household completeness rules. Reload and verify required fields.",
      409,
      {},
      { conflict: true },
    );
  }
  if (code === "23503") {
    return jsonErr("Referenced household record is no longer valid.", 409);
  }
  return jsonErr("Failed to update household member", 500);
}

// --- Phone normalisation ----------------------------------------------------
// Accepts the following unambiguous Indian mobile number formats:
//   10 digits            - 9876543210
//   11 digits, 0-prefix  - 09876543210  (trunk dialling)
//   12 digits, 91-prefix - 919876543210 (country code, no +)
//   13 digits, 091-prefix- 0919876543210 (trunk + country code)
// +91XXXXXXXXXX is stripped of non-digits to 91XXXXXXXXXX (12 digits) above.
// Rejects letters, symbols, or numbers not starting with 6, 7, 8, 9.
// Returns a canonical 10-digit string conforming to ^[6-9][0-9]{9}$, or null.
function normalisePhone(raw: string): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  // Reject numbers containing letters or invalid characters (allow only digits, whitespace, +, -, (, ))
  if (/[^\d\s+\-()]/.test(trimmed)) return null;

  const digits = trimmed.replace(/\D/g, "");
  let candidate: string | null = null;
  if (digits.length === 10) candidate = digits;
  else if (digits.length === 11 && digits.startsWith("0")) candidate = digits.slice(1);
  else if (digits.length === 12 && digits.startsWith("91")) candidate = digits.slice(2);
  else if (digits.length === 13 && digits.startsWith("091")) candidate = digits.slice(3);
  else return null;

  if (candidate && /^[6-9][0-9]{9}$/.test(candidate)) {
    return candidate;
  }
  return null;
}

// --- Cryptographically random temporary password ----------------------------
// 12 chars; guarantees at least one char from each character class.
// NEVER logged, never stored -- returned once to the authorised caller only.
function generateTemporaryPassword(): string {
  const upper = "ABCDEFGHJKLMNPQRSTUVWXYZ";
  const lower = "abcdefghjkmnpqrstuvwxyz";
  const digs = "23456789";
  const syms = "!@#$%&*";
  const all = upper + lower + digs + syms;

  const pick = (set: string): string => {
    const buf = new Uint8Array(1);
    crypto.getRandomValues(buf);
    return set[buf[0] % set.length];
  };

  const mandatory = [pick(upper), pick(lower), pick(digs), pick(syms)];
  const rest: string[] = [];
  for (let i = 0; i < 8; i++) rest.push(pick(all));

  const combined = [...mandatory, ...rest];
  for (let i = combined.length - 1; i > 0; i--) {
    const buf = new Uint8Array(1);
    crypto.getRandomValues(buf);
    const j = buf[0] % (i + 1);
    [combined[i], combined[j]] = [combined[j], combined[i]];
  }
  return combined.join("");
}

// --- Types ------------------------------------------------------------------
type CMRole = "committee" | "admin";

interface CMRow {
  id: string;
  name: string;
  phone_number: string;
  role: CMRole;
  is_active: boolean;
  created_at: string;
  user_id: string;
}

interface PhoneSyncOperation {
  operation_id: string;
  member_id: string;
  user_id: string;
  expected_phone: string;
  desired_phone: string;
  expected_name: string;
  desired_name: string | null;
  name_requested: boolean;
}

const PHONE_SYNC_TABLE = "committee_member_phone_sync_operations";

const ALLOWED_AUTH_EMAIL_DOMAINS = [
  "accounts.ramapuram-mahall.local",
  "staff.ramapuram-mahall.local",
] as const;

type AllowedAuthEmailDomain = (typeof ALLOWED_AUTH_EMAIL_DOMAINS)[number];

const INDIAN_MOBILE_REGEX = /^[6-9][0-9]{9}$/;
const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function isValidUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_REGEX.test(value.trim());
}

function parseRequiredRowVersion(
  value: unknown,
  fieldName = "expected_row_version",
): { ok: true; value: number } | { ok: false; error: string } {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 1) {
    return {
      ok: false,
      error: `Valid integer '${fieldName}' is required`,
    };
  }
  return { ok: true, value };
}

function parsePhoneAuthIdentity(
  email: unknown,
): { phone: string; domain: AllowedAuthEmailDomain } | null {
  if (typeof email !== "string") return null;
  const normalized = email.trim().toLowerCase();
  const match =
    /^([6-9][0-9]{9})@(accounts\.ramapuram-mahall\.local|staff\.ramapuram-mahall\.local)$/.exec(
      normalized,
    );
  if (!match) return null;
  return {
    phone: match[1],
    domain: match[2] as AllowedAuthEmailDomain,
  };
}

function validatePhoneSyncOperation(
  operation: PhoneSyncOperation,
  expectedTarget?: { id: string; user_id: string },
): string | null {
  if (
    !isValidUuid(operation.operation_id) ||
    !isValidUuid(operation.member_id) ||
    !isValidUuid(operation.user_id)
  ) {
    return "Pending phone update contains invalid member or user identifiers. Manual review is required.";
  }
  if (
    expectedTarget &&
    (operation.member_id !== expectedTarget.id ||
      operation.user_id !== expectedTarget.user_id)
  ) {
    return "Pending phone update does not belong to the requested committee member record. Manual review is required.";
  }
  if (
    !INDIAN_MOBILE_REGEX.test(operation.expected_phone) ||
    !INDIAN_MOBILE_REGEX.test(operation.desired_phone) ||
    operation.expected_phone === operation.desired_phone
  ) {
    return "Pending phone update contains an invalid phone transition. Manual review is required.";
  }
  if (
    operation.name_requested &&
    (typeof operation.desired_name !== "string" ||
      operation.desired_name.trim().length === 0)
  ) {
    return "Pending phone update has an invalid requested member name. Manual review is required.";
  }
  return null;
}

function isAuthClientConflictError(err: unknown): boolean {
  if (!err || typeof err !== "object") return false;
  const record = err as { status?: unknown; code?: unknown; message?: unknown };
  const status = typeof record.status === "number" ? record.status : 0;
  if (status >= 400 && status < 500) return true;
  const code = typeof record.code === "string" ? record.code.toLowerCase() : "";
  if (
    code === "email_exists" ||
    code === "phone_exists" ||
    code === "user_already_exists" ||
    code === "conflict"
  ) {
    return true;
  }
  const msg = typeof record.message === "string" ? record.message.toLowerCase() : "";
  return (
    msg.includes("already been registered") ||
    msg.includes("already exists") ||
    msg.includes("email_exists")
  );
}

function isPhoneUpdateRetryMatch(
  pendingOperation: PhoneSyncOperation,
  requestedPhone: string | null,
  requestedName: string | null,
  recoveredName: string,
): boolean {
  if (requestedPhone !== pendingOperation.desired_phone) {
    return false;
  }
  if (requestedName === null) {
    return !pendingOperation.name_requested;
  }
  return pendingOperation.name_requested
    ? requestedName === pendingOperation.desired_name
    : requestedName === recoveredName;
}

const MEMBER_SELECT_COLUMNS =
  "id, house_id, full_name, gender, age, relation, marital_status, education, education_details, education_status, occupation, occupation_details, madrasa_education, disease, is_bedridden, has_cancer, has_kidney_disease, has_disability_over_40_percent, has_other_health_condition, other_health_condition_details, is_orphan_under_18, blood_group, interested_in_blood_donation, wants_competitive_exam_training, remarks, unmarried_after_30, date_of_birth, row_version";

const MAX_EXPECTED_MEMBER_COUNT = 2147483647;

const ALLOWED_HOUSE_TYPES = ["Oodu", "Terrace", "Rented"] as const;
const ALLOWED_RATION_CARD_TYPES = [
  "Yellow (BPL)",
  "Pink (AAY)",
  "Blue (APL)",
  "White (NPHH)",
] as const;
const ALLOWED_WARD_NUMBERS = ["1", "2", "3", "4"] as const;
const LOCALITIES_BY_WARD: Record<string, readonly string[]> = {
  "1": [
    "Naranath",
    "Melechola",
    "Blockpadi",
    "Pallipadi",
    "Konimukk",
    "Schoolpadi",
    "Kallaramkunnu",
    "Avathkattil Kulambu",
    "Mele Kalavu",
    "Konganpara",
    "Urunian Kulambu",
  ],
  "2": [
    "Konganpara",
    "Manakkalthodi",
    "Avathkattil",
    "Valiyakulam",
    "Pee paadam",
    "Nellisheri Mukk",
    "Kalakkapara Mukk",
    "Erikkinkode",
    "Mollakka School",
    "Veluthedath Mukk",
  ],
  "3": [
    "Thayyil Mukk",
    "Thekkepuram",
    "Poolenkunnan Kulambu",
    "Rahath Nagar",
    "Schoolpadi",
    "Mambatta kunnu",
    "Kallayi mukk",
    "Chovvana",
  ],
  "4": [
    "Punarppa",
    "Naranath",
    "porunnunparambu",
    "Blockpadi",
    "palliayal",
    "Thottathodi Kadavu",
    "Kallayi mukk",
    "pallipadi",
    "Kodumbally",
    "Karinchapadi",
    "Chovvana",
  ],
};

const ALLOWED_HOUSE_DETAILS_FIELDS = [
  "head_name",
  "father_name",
  "father_alive",
  "house_name",
  "mahall_ward_number",
  "locality",
  "phone_number",
  "whatsapp_number",
  "house_type",
  "ration_card_type",
  "expected_member_count",
] as const;

const EDITABLE_HOUSEHOLD_STATUSES = new Set([
  "draft",
  "pending",
  "approved",
]);

const HOUSE_DETAILS_SELECT_COLUMNS =
  "id, house_id, mahall_house_number, head_name, father_name, father_alive, house_name, mahall_ward_number, locality, phone_number, whatsapp_number, house_type, ration_card_type, expected_member_count, row_version, updated_at";

const ALLOWED_SAVE_HOUSE_DETAILS_TOP_KEYS = new Set([
  "action",
  "house_id",
  "expected_row_version",
  "updates",
]);

function parseOptionalEnumText(
  value: unknown,
  fieldName: string,
  allowedValues: readonly string[],
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  if (typeof value !== "string") {
    return { ok: false, error: `'${fieldName}' must be a string or null` };
  }
  const trimmed = value.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if (allowedValues.includes(trimmed)) {
    return { ok: true, value: trimmed };
  }
  return {
    ok: false,
    error: `'${fieldName}' must be one of ${allowedValues.join(", ")} or null`,
  };
}

function validateHouseDetailsUpdatesShape(
  rawUpdates: Record<string, unknown>,
): { ok: true } | { ok: false; error: string } {
  const keys = Object.keys(rawUpdates);
  if (keys.length === 0) {
    return {
      ok: false,
      error: "'updates' must contain at least one editable household field",
    };
  }

  for (const key of keys) {
    if (!(ALLOWED_HOUSE_DETAILS_FIELDS as readonly string[]).includes(key)) {
      return {
        ok: false,
        error: `Field '${key}' is protected or not editable`,
      };
    }
  }

  return { ok: true };
}

function validateAndSanitizeHouseDetailsUpdates(
  rawUpdates: Record<string, unknown>,
  options: { allowPartialDraft: boolean },
):
  | { ok: true; updates: Record<string, unknown> }
  | { ok: false; error: string } {
  const shape = validateHouseDetailsUpdatesShape(rawUpdates);
  if (!shape.ok) return shape;

  const sanitized: Record<string, unknown> = {};

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "head_name")) {
    const parsed = parseOptionalTrimmedText(rawUpdates.head_name, "head_name");
    if (!parsed.ok) return parsed;
    if (!options.allowPartialDraft && !parsed.value) {
      return { ok: false, error: "'head_name' is required" };
    }
    sanitized.head_name = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "father_name")) {
    const parsed = parseOptionalTrimmedText(
      rawUpdates.father_name,
      "father_name",
    );
    if (!parsed.ok) return parsed;
    sanitized.father_name = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "father_alive")) {
    const parsed = parseOptionalTriStateBoolean(
      rawUpdates.father_alive,
      "father_alive",
    );
    if (!parsed.ok) return parsed;
    sanitized.father_alive = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "house_name")) {
    const parsed = parseOptionalTrimmedText(
      rawUpdates.house_name,
      "house_name",
    );
    if (!parsed.ok) return parsed;
    if (!options.allowPartialDraft && !parsed.value) {
      return { ok: false, error: "'house_name' is required" };
    }
    sanitized.house_name = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "mahall_ward_number")) {
    const parsed = parseOptionalEnumText(
      rawUpdates.mahall_ward_number,
      "mahall_ward_number",
      ALLOWED_WARD_NUMBERS,
    );
    if (!parsed.ok) return parsed;
    sanitized.mahall_ward_number = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "locality")) {
    const parsed = parseOptionalTrimmedText(
      rawUpdates.locality,
      "locality",
      120,
    );
    if (!parsed.ok) return parsed;
    sanitized.locality = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "phone_number")) {
    const rawPhone = rawUpdates.phone_number;
    if (rawPhone === null || rawPhone === undefined) {
      if (!options.allowPartialDraft) {
        return {
          ok: false,
          error:
            "'phone_number' must be a valid 10-digit Indian mobile number",
        };
      }
      sanitized.phone_number = null;
    } else if (typeof rawPhone !== "string") {
      return {
        ok: false,
        error:
          "'phone_number' must be a valid 10-digit Indian mobile number",
      };
    } else {
      const trimmedPhone = rawPhone.trim();
      if (trimmedPhone.length === 0) {
        if (!options.allowPartialDraft) {
          return {
            ok: false,
            error:
              "'phone_number' must be a valid 10-digit Indian mobile number",
          };
        }
        sanitized.phone_number = null;
      } else {
        const normalised = normalisePhone(trimmedPhone);
        if (!normalised) {
          return {
            ok: false,
            error:
              "'phone_number' must be a valid 10-digit Indian mobile number",
          };
        }
        sanitized.phone_number = normalised;
      }
    }
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "whatsapp_number")) {
    const rawWa = rawUpdates.whatsapp_number;
    if (rawWa === null || rawWa === undefined) {
      sanitized.whatsapp_number = null;
    } else if (typeof rawWa !== "string") {
      return {
        ok: false,
        error: "'whatsapp_number' must be a string or null",
      };
    } else {
      const trimmed = rawWa.trim();
      if (trimmed.length === 0) {
        sanitized.whatsapp_number = null;
      } else {
        if (/[^\d\s+\-()]/.test(trimmed)) {
          return {
            ok: false,
            error:
              "'whatsapp_number' must contain 7 to 15 digits or be empty",
          };
        }
        const digits = trimmed.replace(/\D/g, "");
        if (!/^\d{7,15}$/.test(digits)) {
          return {
            ok: false,
            error:
              "'whatsapp_number' must contain 7 to 15 digits or be empty",
          };
        }
        sanitized.whatsapp_number = digits;
      }
    }
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "house_type")) {
    const parsed = parseOptionalEnumText(
      rawUpdates.house_type,
      "house_type",
      ALLOWED_HOUSE_TYPES,
    );
    if (!parsed.ok) return parsed;
    sanitized.house_type = parsed.value;
  }

  if (Object.prototype.hasOwnProperty.call(rawUpdates, "ration_card_type")) {
    const parsed = parseOptionalEnumText(
      rawUpdates.ration_card_type,
      "ration_card_type",
      ALLOWED_RATION_CARD_TYPES,
    );
    if (!parsed.ok) return parsed;
    sanitized.ration_card_type = parsed.value;
  }

  if (
    Object.prototype.hasOwnProperty.call(rawUpdates, "expected_member_count")
  ) {
    const rawCount = rawUpdates.expected_member_count;
    if (rawCount === null || rawCount === undefined) {
      if (!options.allowPartialDraft) {
        return {
          ok: false,
          error:
            `'expected_member_count' must be a whole number from 1 to ${MAX_EXPECTED_MEMBER_COUNT} (including the household head)`,
        };
      }
      sanitized.expected_member_count = null;
    } else if (
      typeof rawCount === "number" &&
      Number.isSafeInteger(rawCount) &&
      rawCount >= 1 &&
      rawCount <= MAX_EXPECTED_MEMBER_COUNT
    ) {
      sanitized.expected_member_count = rawCount;
    } else {
      return {
        ok: false,
        error:
          `'expected_member_count' must be a whole number from 1 to ${MAX_EXPECTED_MEMBER_COUNT} (including the household head)`,
      };
    }
  }

  return { ok: true, updates: sanitized };
}

const BACKUP_PAGE_SIZE = 500;
const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type BackupTableName =
  | "houses"
  | "house_details"
  | "members"
  | "household_users"
  | "approvals";

interface BackupFieldSchema {
  name: string;
  type: string;
}

const BACKUP_TABLE_SCHEMA: Record<BackupTableName, readonly BackupFieldSchema[]> = {
  houses: [
    { name: "id", type: "uuid" },
    { name: "mahall_house_number", type: "text" },
    { name: "phone_number", type: "text" },
    { name: "is_approved", type: "boolean" },
    { name: "status", type: "text" },
    { name: "claimed_at", type: "timestamptz" },
    { name: "mahall_ward_number", type: "text" },
    { name: "locality", type: "text" },
    { name: "created_at", type: "timestamp" },
  ],
  house_details: [
    { name: "id", type: "uuid" },
    { name: "house_id", type: "uuid" },
    { name: "mahall_house_number", type: "text" },
    { name: "head_name", type: "text" },
    { name: "father_name", type: "text" },
    { name: "father_alive", type: "boolean" },
    { name: "house_name", type: "text" },
    { name: "mahall_ward_number", type: "text" },
    { name: "locality", type: "text" },
    { name: "phone_number", type: "text" },
    { name: "whatsapp_number", type: "text" },
    { name: "house_type", type: "text" },
    { name: "ration_card_type", type: "text" },
    { name: "created_at", type: "timestamptz" },
    { name: "expected_member_count", type: "integer" },
  ],
  members: [
    { name: "id", type: "uuid" },
    { name: "house_id", type: "uuid" },
    { name: "full_name", type: "text" },
    { name: "gender", type: "text" },
    { name: "date_of_birth", type: "date" },
    { name: "age", type: "integer" },
    { name: "relation", type: "text" },
    { name: "marital_status", type: "text" },
    { name: "education", type: "text" },
    { name: "occupation", type: "text" },
    { name: "madrasa_education", type: "text" },
    { name: "disease", type: "text" },
    { name: "is_bedridden", type: "boolean" },
    { name: "has_cancer", type: "boolean" },
    { name: "has_kidney_disease", type: "boolean" },
    { name: "has_disability_over_40_percent", type: "boolean" },
    { name: "has_other_health_condition", type: "boolean" },
    { name: "other_health_condition_details", type: "text" },
    { name: "is_orphan_under_18", type: "boolean" },
    { name: "blood_group", type: "text" },
    { name: "interested_in_blood_donation", type: "boolean" },
    { name: "remarks", type: "text" },
    { name: "created_at", type: "timestamp" },
    { name: "unmarried_after_30", type: "text" },
    { name: "education_details", type: "text" },
    { name: "education_status", type: "text" },
    { name: "occupation_details", type: "text" },
    { name: "wants_competitive_exam_training", type: "boolean" },
  ],
  household_users: [
    { name: "id", type: "uuid" },
    { name: "user_id", type: "uuid" },
    { name: "house_id", type: "uuid" },
    { name: "created_at", type: "timestamptz" },
  ],
  approvals: [
    { name: "id", type: "uuid" },
    { name: "house_id", type: "uuid" },
    { name: "approved_by", type: "uuid" },
    { name: "approver_name", type: "text" },
    { name: "approver_role", type: "text" },
    { name: "status", type: "text" },
    { name: "remark", type: "text" },
    { name: "created_at", type: "timestamp" },
  ],
};

const ALLOWED_UNIVERSAL_SEARCH_FILTER_KEYS = new Set([
  "view_mode",
  "search",
  "status_scope",
  "ward",
  "locality",
  "house_type",
  "ration_card_type",
  "father_alive",
  "min_members",
  "max_members",
  "relation",
  "gender",
  "marital_status",
  "unmarried_after_30",
  "education",
  "education_status",
  "madrasa_education",
  "occupation",
  "blood_group",
  "min_age",
  "max_age",
  "is_bedridden",
  "has_cancer",
  "has_kidney_disease",
  "has_disability_over_40_percent",
  "has_other_health_condition",
  "is_orphan_under_18",
  "interested_in_blood_donation",
  "wants_competitive_exam_training",
  "any_health_condition",
  "sort_by",
  "limit",
  "offset",
]);

function sanitizeUniversalSearchFilters(
  rawFilters: unknown,
): { ok: true; filters: Record<string, unknown> } | { ok: false; error: string } {
  if (rawFilters === undefined || rawFilters === null) {
    return { ok: true, filters: {} };
  }
  if (
    typeof rawFilters !== "object" ||
    Array.isArray(rawFilters)
  ) {
    return { ok: false, error: "'filters' must be a JSON object" };
  }
  const input = rawFilters as Record<string, unknown>;
  const sanitized: Record<string, unknown> = {};
  for (const [key, val] of Object.entries(input)) {
    if (!ALLOWED_UNIVERSAL_SEARCH_FILTER_KEYS.has(key)) continue;
    if (val === undefined || val === null) continue;
    if (typeof val === "string") {
      const trimmed = val.trim();
      if (trimmed.length > 0) {
        sanitized[key] = trimmed.slice(0, 120);
      }
    } else if (typeof val === "boolean") {
      sanitized[key] = val;
    } else if (typeof val === "number" && Number.isInteger(val) && val >= 0) {
      sanitized[key] = val;
    }
  }
  return { ok: true, filters: sanitized };
}

function isBackupTableName(value: string): value is BackupTableName {
  return Object.prototype.hasOwnProperty.call(BACKUP_TABLE_SCHEMA, value);
}

function pickAllowlistedBackupRow(
  tableName: BackupTableName,
  rawData: unknown,
): Record<string, unknown> {
  const source =
    typeof rawData === "object" && rawData !== null && !Array.isArray(rawData)
      ? (rawData as Record<string, unknown>)
      : {};
  const result: Record<string, unknown> = {};
  for (const field of BACKUP_TABLE_SCHEMA[tableName]) {
    result[field.name] = Object.prototype.hasOwnProperty.call(
      source,
      field.name,
    )
      ? (source[field.name] ?? null)
      : null;
  }
  return result;
}

// --- Main handler -----------------------------------------------------------
Deno.serve(async (req: Request): Promise<Response> => {
  // Pre-flight CORS
  if (req.method === "OPTIONS") return corsOk();
  if (req.method !== "POST") return jsonErr("Method not allowed", 405);

  // 1. Resolve env vars
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!supabaseUrl || !serviceRoleKey) {
    console.error("Missing required environment variables");
    return jsonErr("Server misconfiguration", 500);
  }

  // Create the privileged client only on the server.
  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false },
  });

  let body: Record<string, unknown>;
  try {
    const parsedBody: unknown = await req.json();
    if (
      typeof parsedBody !== "object" ||
      parsedBody === null ||
      Array.isArray(parsedBody)
    ) {
      return jsonErr("Invalid JSON body", 400);
    }
    body = parsedBody as Record<string, unknown>;
  } catch {
    return jsonErr("Invalid JSON body", 400);
  }

  const action = typeof body.action === "string" ? body.action.trim() : "";
  if (!action) return jsonErr("Missing 'action' field", 400);

  const authResult = await resolveAuthorizedStaffCaller(
    adminClient as unknown as Pick<AdminClientForHeadTransfer, "auth" | "from">,
    req,
    jsonErr,
  );
  if (!authResult.ok) {
    return authResult.response;
  }
  const { callerUser, caller, isAdmin } = authResult;

  const syncGlobalAndHouseholdPhone = async (
    userId: string,
    newPhone: string,
  ): Promise<{ success: true } | { success: false; response: Response }> => {
    const { data: syncData, error: syncErr } = await adminClient.rpc(
      "sync_staff_household_phone",
      {
        p_user_id: userId,
        p_new_phone: newPhone,
      },
    );

    if (syncErr) {
      const errCode =
        typeof syncErr.code === "string" ? syncErr.code.trim() : "unknown";
      console.error("phone sync transactional rpc, code:", errCode);
      if (errCode === "23505") {
        return {
          success: false,
          response: jsonErr(
            "Phone update was applied to staff records, but the requested phone conflicts with an existing user identity or household. The update remains pending for recovery.",
            409,
          ),
        };
      }
      if (errCode === "40001" || errCode === "40P01") {
        return {
          success: false,
          response: jsonErr(
            "Phone update was applied to staff records, but household synchronization encountered concurrent modification. The update remains pending for recovery.",
            409,
          ),
        };
      }
      return {
        success: false,
        response: jsonErr(
          "Phone update was applied to staff records, but household phone identity synchronization failed. The update remains pending for recovery.",
          503,
        ),
      };
    }

    const syncObj =
      syncData && typeof syncData === "object" && !Array.isArray(syncData)
        ? (syncData as Record<string, unknown>)
        : null;
    if (
      !syncObj ||
      syncObj.synced !== true ||
      syncObj.user_id !== userId ||
      syncObj.phone_number !== newPhone
    ) {
      return {
        success: false,
        response: jsonErr(
          "Phone update was applied to staff records, but household phone identity synchronization could not be confirmed. The update remains pending for recovery.",
          503,
        ),
      };
    }

    return { success: true };
  };

  const checkTargetHouseholdCredentialRestriction = async (
    targetUserId: string,
    errorMessage: string,
    status = 403,
  ): Promise<Response | null> => {
    // Self-service changes for the authenticated caller's own account stay permitted.
    if (targetUserId === callerUser.id) {
      return null;
    }

    const { data: householdRows, error: hhErr } = await adminClient
      .from("household_users")
      .select("id")
      .eq("user_id", targetUserId)
      .limit(1);

    if (hhErr) {
      console.error("household link credential guard failed, code:", hhErr.code);
      return jsonErr(
        "Could not verify whether target account is linked to a household.",
        500,
      );
    }

    if ((householdRows?.length ?? 0) > 0) {
      return jsonErr(errorMessage, status);
    }

    return null;
  };

  const mergePhoneMetadata = (
    existingMetadata: unknown,
    phoneNumber: string,
  ): Record<string, unknown> => ({
    ...(existingMetadata &&
    typeof existingMetadata === "object" &&
    !Array.isArray(existingMetadata)
      ? (existingMetadata as Record<string, unknown>)
      : {}),
    phone_number: phoneNumber,
  });

  const finishPhoneOperation = async (
    operation: PhoneSyncOperation,
    expectedTarget?: { id: string; user_id: string },
  ): Promise<
    | { member: CMRow; nameConflict: boolean }
    | { response: Response }
  > => {
    const operationValidationError = validatePhoneSyncOperation(
      operation,
      expectedTarget,
    );
    if (operationValidationError) {
      return { response: jsonErr(operationValidationError, 409) };
    }

    const credentialRestriction =
      await checkTargetHouseholdCredentialRestriction(
        operation.user_id,
        "Phone changes are not permitted for another member's shared household account.",
        403,
      );
    if (credentialRestriction) {
      return { response: credentialRestriction };
    }

    const memberSelection =
      "id, name, phone_number, role, is_active, created_at, user_id";

    // Verify target row ownership and current phone before touching Auth state.
    const { data: initialMember, error: initialMemberErr } = await adminClient
      .from("committee_members")
      .select(memberSelection)
      .eq("id", operation.member_id)
      .maybeSingle<CMRow>();
    if (initialMemberErr) {
      console.error("phone sync member precheck, code:", initialMemberErr.code);
      return {
        response: jsonErr(
          "Phone update is pending; database state could not be verified. Retry later.",
          503,
        ),
      };
    }
    if (!initialMember) {
      return {
        response: jsonErr(
          "Pending phone update targets a committee member record that no longer exists. Manual review is required.",
          409,
        ),
      };
    }
    if (
      initialMember.user_id !== operation.user_id ||
      (expectedTarget &&
        (initialMember.id !== expectedTarget.id ||
          initialMember.user_id !== expectedTarget.user_id))
    ) {
      return {
        response: jsonErr(
          "Pending phone update does not match the committee member account owner. Manual review is required.",
          409,
        ),
      };
    }
    if (
      initialMember.phone_number !== operation.expected_phone &&
      initialMember.phone_number !== operation.desired_phone
    ) {
      return {
        response: jsonErr(
          "Phone update is pending because the database phone differs from both the expected and requested identity. Manual review is required.",
          409,
        ),
      };
    }

    const { data: authResult, error: authReadErr } =
      await adminClient.auth.admin.getUserById(operation.user_id);
    if (authReadErr || !authResult.user) {
      console.error(
        "phone sync Auth lookup, status:",
        authReadErr?.status ?? "unknown",
      );
      return {
        response: jsonErr(
          "Phone update is pending; authentication state could not be verified. Retry later.",
          503,
        ),
      };
    }
    if (authResult.user.id !== operation.user_id) {
      return {
        response: jsonErr(
          "Phone update is pending because the Auth user identifier does not match the committee member account. Manual review is required.",
          409,
        ),
      };
    }

    const parsedAuth = parsePhoneAuthIdentity(authResult.user.email);
    if (!parsedAuth) {
      return {
        response: jsonErr(
          "Phone update is pending because the Auth email domain or identity format is unsupported. Manual review is required.",
          409,
        ),
      };
    }
    if (
      parsedAuth.phone !== operation.expected_phone &&
      parsedAuth.phone !== operation.desired_phone
    ) {
      return {
        response: jsonErr(
          "Phone update is pending because the Auth email differs from both the expected and requested identity. Manual review is required.",
          409,
        ),
      };
    }

    // Preserve the existing internal domain (@accounts vs legacy @staff).
    const expectedEmail = `${operation.expected_phone}@${parsedAuth.domain}`;
    const desiredEmail = `${operation.desired_phone}@${parsedAuth.domain}`;

    if (parsedAuth.phone === operation.expected_phone) {
      const { error: authUpdateErr } =
        await adminClient.auth.admin.updateUserById(operation.user_id, {
          email: desiredEmail,
          user_metadata: mergePhoneMetadata(
            authResult.user.user_metadata,
            operation.desired_phone,
          ),
        });
      if (authUpdateErr) {
        const { data: verifyResult, error: verifyErr } =
          await adminClient.auth.admin.getUserById(operation.user_id);
        if (verifyErr || !verifyResult.user) {
          console.error(
            "phone sync Auth verification, status:",
            verifyErr?.status ?? "unknown",
          );
          return {
            response: jsonErr(
              "Phone update is pending; authentication state could not be verified. Retry later.",
              503,
            ),
          };
        }
        if (verifyResult.user.id !== operation.user_id) {
          return {
            response: jsonErr(
              "Phone update is pending because the verified Auth account does not match the target member. Manual review is required.",
              409,
            ),
          };
        }
        if ((verifyResult.user.email ?? "").trim().toLowerCase() !== desiredEmail) {
          if (
            (verifyResult.user.email ?? "").trim().toLowerCase() === expectedEmail &&
            initialMember.phone_number === operation.expected_phone &&
            isAuthClientConflictError(authUpdateErr)
          ) {
            const { error: cleanupErr } = await adminClient
              .from(PHONE_SYNC_TABLE)
              .delete()
              .eq("operation_id", operation.operation_id)
              .eq("member_id", operation.member_id);
            if (cleanupErr) {
              console.error(
                "phone sync operation cleanup, code:",
                cleanupErr.code,
              );
              return {
                response: jsonErr(
                  "Phone update was rejected and remains pending for recovery.",
                  503,
                ),
              };
            }
            return {
              response: jsonErr(
                "Authentication rejected the new phone identity. No database phone change was made.",
                409,
              ),
            };
          }
          if (isAuthClientConflictError(authUpdateErr)) {
            return {
              response: jsonErr(
                "Authentication rejected the requested phone identity while the pending update requires recovery review.",
                409,
              ),
            };
          }
          return {
            response: jsonErr(
              "Phone update is pending because authentication state is uncertain. Retry later.",
              503,
            ),
          };
        }
      }
    }

    const { data: syncedAuthResult, error: syncedAuthReadErr } =
      await adminClient.auth.admin.getUserById(operation.user_id);
    if (syncedAuthReadErr || !syncedAuthResult.user) {
      console.error(
        "phone sync Auth verification, status:",
        syncedAuthReadErr?.status ?? "unknown",
      );
      return {
        response: jsonErr(
          "Phone update is pending; authentication state could not be verified. Retry later.",
          503,
        ),
      };
    }
    if (syncedAuthResult.user.id !== operation.user_id) {
      return {
        response: jsonErr(
          "Phone update is pending because the synchronized Auth user does not match the target member. Manual review is required.",
          409,
        ),
      };
    }
    const syncedEmail = (syncedAuthResult.user.email ?? "").trim().toLowerCase();
    if (syncedEmail !== desiredEmail) {
      return {
        response: jsonErr(
          "Phone update is pending because the Auth email changed concurrently. Manual review is required.",
          409,
        ),
      };
    }
    if (
      syncedAuthResult.user.user_metadata?.phone_number !==
      operation.desired_phone
    ) {
      const { data: metaUpdateResult, error: metadataErr } =
        await adminClient.auth.admin.updateUserById(operation.user_id, {
          user_metadata: mergePhoneMetadata(
            syncedAuthResult.user.user_metadata,
            operation.desired_phone,
          ),
        });
      const updatedMetaUser = metaUpdateResult?.user ?? null;
      const metadataAgreedDirectly =
        !metadataErr &&
        updatedMetaUser !== null &&
        updatedMetaUser.id === operation.user_id &&
        (updatedMetaUser.email ?? "").trim().toLowerCase() === desiredEmail &&
        updatedMetaUser.user_metadata?.phone_number === operation.desired_phone;
      if (metadataErr || !metadataAgreedDirectly) {
        if (metadataErr) {
          console.error(
            "phone sync metadata, status:",
            metadataErr.status ?? "unknown",
          );
        }
        const { data: verifyMetadataResult, error: verifyMetadataErr } =
          await adminClient.auth.admin.getUserById(operation.user_id);
        if (
          verifyMetadataErr ||
          !verifyMetadataResult.user ||
          verifyMetadataResult.user.id !== operation.user_id ||
          (verifyMetadataResult.user.email ?? "").trim().toLowerCase() !==
            desiredEmail ||
          verifyMetadataResult.user.user_metadata?.phone_number !==
            operation.desired_phone
        ) {
          return {
            response: jsonErr(
              "Phone update is pending; Auth metadata could not be synchronized. Retry later.",
              503,
            ),
          };
        }
      }
    }

    const completeSyncedPhoneOperation = async (
      confirmedMember: CMRow,
      nameConflict: boolean,
    ): Promise<
      | { member: CMRow; nameConflict: boolean }
      | { response: Response }
    > => {
      if (
        confirmedMember.id !== operation.member_id ||
        confirmedMember.user_id !== operation.user_id ||
        confirmedMember.phone_number !== operation.desired_phone
      ) {
        return {
          response: jsonErr(
            "Phone update is pending because the committee member record does not match the synchronized Auth identity. Retry later.",
            409,
          ),
        };
      }

      const syncResult = await syncGlobalAndHouseholdPhone(
        operation.user_id,
        operation.desired_phone,
      );
      if (!syncResult.success) {
        return { response: syncResult.response };
      }

      const { data: identityRow, error: identityCheckErr } = await adminClient
        .from("user_phone_identities")
        .select("user_id, phone_number")
        .eq("user_id", operation.user_id)
        .maybeSingle<{ user_id: string; phone_number: string }>();
      if (
        identityCheckErr ||
        !identityRow ||
        identityRow.user_id !== operation.user_id ||
        identityRow.phone_number !== operation.desired_phone
      ) {
        return {
          response: jsonErr(
            "Phone update is pending because global phone identity verification did not match. Retry later.",
            503,
          ),
        };
      }

      const { error: completeErr } = await adminClient
        .from(PHONE_SYNC_TABLE)
        .delete()
        .eq("operation_id", operation.operation_id)
        .eq("member_id", operation.member_id);
      if (completeErr) {
        console.error("phone sync completion, code:", completeErr.code);
        return {
          response: jsonErr(
            "Phone update was applied but remains pending for recovery. Retry later.",
            503,
          ),
        };
      }

      return { member: confirmedMember, nameConflict };
    };

    const memberUpdates: Record<string, unknown> = {
      phone_number: operation.desired_phone,
    };
    if (operation.name_requested && operation.desired_name !== null) {
      memberUpdates.name = operation.desired_name;
    }

    let dbUpdate = adminClient
      .from("committee_members")
      .update(memberUpdates)
      .eq("id", operation.member_id)
      .eq("user_id", operation.user_id)
      .eq("phone_number", operation.expected_phone);
    if (operation.name_requested) {
      dbUpdate = dbUpdate.eq("name", operation.expected_name);
    }
    const { data: updatedMember, error: dbUpdateErr } = await dbUpdate
      .select(memberSelection)
      .maybeSingle<CMRow>();
    if (updatedMember) {
      return completeSyncedPhoneOperation(updatedMember, false);
    }

    if (dbUpdateErr) {
      console.error("phone sync database update, code:", dbUpdateErr.code);
      if (dbUpdateErr.code === "23505") {
        return {
          response: jsonErr(
            "Phone update could not complete because another committee member already uses this phone number. The update remains pending so existing identities are preserved.",
            409,
          ),
        };
      }
    }

    const { data: currentMember, error: currentMemberErr } =
      await adminClient
        .from("committee_members")
        .select(memberSelection)
        .eq("id", operation.member_id)
        .maybeSingle<CMRow>();
    if (currentMemberErr || !currentMember) {
      console.error(
        "phone sync database verification, code:",
        currentMemberErr?.code ?? "not_found",
      );
      return {
        response: jsonErr(
          "Phone update is pending; database state could not be verified. Retry later.",
          503,
        ),
      };
    }
    if (currentMember.user_id !== operation.user_id) {
      return {
        response: jsonErr(
          "Phone update is pending because the committee member account owner changed concurrently. Manual review is required.",
          409,
        ),
      };
    }

    let nameConflict = false;
    if (currentMember.phone_number === operation.desired_phone) {
      if (
        operation.name_requested &&
        operation.desired_name !== null &&
        currentMember.name === operation.expected_name &&
        currentMember.name !== operation.desired_name
      ) {
        const { data: renamedMember, error: renameErr } = await adminClient
          .from("committee_members")
          .update({ name: operation.desired_name })
          .eq("id", operation.member_id)
          .eq("user_id", operation.user_id)
          .eq("phone_number", operation.desired_phone)
          .eq("name", operation.expected_name)
          .select(memberSelection)
          .maybeSingle<CMRow>();
        if (renamedMember) {
          currentMember.name = renamedMember.name;
        } else if (renameErr) {
          console.error("phone sync name update, code:", renameErr.code);
        }
      }
      if (
        operation.name_requested &&
        operation.desired_name !== null &&
        currentMember.name !== operation.desired_name
      ) {
        if (currentMember.name !== operation.expected_name) {
          nameConflict = true;
        } else {
          return {
            response: jsonErr(
              "Phone update is pending; the requested name could not be verified. Retry later.",
              503,
            ),
          };
        }
      }
    } else if (
      currentMember.phone_number === operation.expected_phone &&
      operation.name_requested &&
      currentMember.name !== operation.expected_name
    ) {
      const { data: phoneOnlyMember, error: phoneOnlyErr } =
        await adminClient
          .from("committee_members")
          .update({ phone_number: operation.desired_phone })
          .eq("id", operation.member_id)
          .eq("user_id", operation.user_id)
          .eq("phone_number", operation.expected_phone)
          .select(memberSelection)
          .maybeSingle<CMRow>();
      if (phoneOnlyMember) {
        currentMember.phone_number = phoneOnlyMember.phone_number;
        currentMember.name = phoneOnlyMember.name;
        nameConflict = true;
      } else {
        if (phoneOnlyErr) {
          console.error(
            "phone sync conditional update, code:",
            phoneOnlyErr.code,
          );
          if (phoneOnlyErr.code === "23505") {
            return {
              response: jsonErr(
                "Phone update could not complete because another committee member already uses this phone number. The update remains pending so existing identities are preserved.",
                409,
              ),
            };
          }
        }
        return {
          response: jsonErr(
            "Phone update is pending because the member record changed concurrently. Retry later.",
            409,
          ),
        };
      }
    } else if (currentMember.phone_number === operation.expected_phone) {
      return {
        response: jsonErr(
          "Phone update is pending because the database write did not complete. Retry later.",
          503,
        ),
      };
    } else {
      return {
        response: jsonErr(
          "Phone update is pending because the database phone changed concurrently. Manual review is required.",
          409,
        ),
      };
    }

    return completeSyncedPhoneOperation(currentMember, nameConflict);
  };

  type AuthIdentityProtectionResult =
    | { protected: false }
    | {
        protected: true;
        hasHouseholdMapping: boolean;
        hasCommitteeRecord: boolean;
      }
    | { error: string };

  /**
   * Fail-closed identity guard executed before any Auth deletion in household,
   * archive, or committee cleanup flows. Blocks deletion if `authUserId` is
   * currently linked in `household_users` or `committee_members` (including
   * inactive staff rows), or if either verification query fails.
   */
  const checkAuthIdentityProtection = async (
    authUserId: string,
  ): Promise<AuthIdentityProtectionResult> => {
    const cleanUserId = authUserId.trim();
    if (!cleanUserId) {
      return { error: "Missing auth_user_id for identity protection check" };
    }

    const [
      { data: householdRows, error: householdErr },
      { data: committeeRows, error: committeeErr },
    ] = await Promise.all([
      adminClient
        .from("household_users")
        .select("id")
        .eq("user_id", cleanUserId)
        .limit(1),
      adminClient
        .from("committee_members")
        .select("id")
        .eq("user_id", cleanUserId)
        .limit(1),
    ]);

    if (householdErr || committeeErr) {
      console.error(
        "auth identity protection check failed:",
        householdErr?.code ?? committeeErr?.code ?? "query_error",
      );
      return {
        error: "Could not verify whether Auth identity is shared; deletion aborted.",
      };
    }

    const hasHouseholdMapping = (householdRows?.length ?? 0) > 0;
    const hasCommitteeRecord = (committeeRows?.length ?? 0) > 0;
    if (hasHouseholdMapping || hasCommitteeRecord) {
      return {
        protected: true,
        hasHouseholdMapping,
        hasCommitteeRecord,
      };
    }

    return { protected: false };
  };

  const cleanupHouseholdOrArchiveAuth = async (params: {
    houseId: string;
    reason: "household_removal" | "house_archived";
    authUserId: string | null | undefined;
    shouldDeleteAuthUser: boolean;
    isStaffProtected: boolean;
    actionPastTense: string;
    successMessage: string;
  }): Promise<Response> => {
    const {
      houseId,
      reason,
      authUserId,
      shouldDeleteAuthUser,
      isStaffProtected,
      actionPastTense,
      successMessage,
    } = params;

    if (shouldDeleteAuthUser && authUserId) {
      const protection = await checkAuthIdentityProtection(authUserId);
      if ("error" in protection) {
        const { error: failUpdateErr } = await adminClient
          .from("pending_auth_cleanups")
          .update({
            status: "failed",
            error_message: protection.error,
            attempts: 1,
            last_attempt_at: new Date().toISOString(),
            updated_at: new Date().toISOString(),
          })
          .eq("house_id", houseId)
          .eq("auth_user_id", authUserId)
          .eq("reason", reason)
          .eq("status", "pending");
        if (failUpdateErr) {
          console.error(
            `pending_auth_cleanups failure update failed (${reason}):`,
            failUpdateErr.code,
          );
        }

        return jsonErr(
          `${actionPastTense}, but Auth account cleanup is pending reconciliation.`,
          502,
        );
      }

      if (protection.protected) {
        const { error: skipUpdateErr } = await adminClient
          .from("pending_auth_cleanups")
          .update({
            status: "completed",
            error_message: "skipped_protected_identity",
            updated_at: new Date().toISOString(),
          })
          .eq("house_id", houseId)
          .eq("auth_user_id", authUserId)
          .eq("reason", reason)
          .neq("status", "completed");
        if (skipUpdateErr) {
          console.error(
            `pending_auth_cleanups skip update failed (${reason}):`,
            skipUpdateErr.code,
          );
          return jsonErr(
            `${actionPastTense} and shared Auth identity preserved, but cleanup status reconciliation failed.`,
            502,
          );
        }

        return jsonOk({
          message: `${actionPastTense}; Auth account cleanup skipped to protect shared identity`,
          house_id: houseId,
          auth_cleanup_status: "skipped_protected_identity",
        });
      }

      const { error: delAuthErr } = await adminClient.auth.admin.deleteUser(
        authUserId,
      );
      if (delAuthErr) {
        console.error(
          `${reason}: failed to delete Auth user ${authUserId}:`,
          delAuthErr.message,
        );
        const { error: failUpdateErr } = await adminClient
          .from("pending_auth_cleanups")
          .update({
            status: "failed",
            error_message: delAuthErr.message,
            attempts: 1,
            last_attempt_at: new Date().toISOString(),
            updated_at: new Date().toISOString(),
          })
          .eq("house_id", houseId)
          .eq("auth_user_id", authUserId)
          .eq("reason", reason)
          .eq("status", "pending");
        if (failUpdateErr) {
          console.error(
            `pending_auth_cleanups failure update failed (${reason}):`,
            failUpdateErr.code,
          );
        }

        return jsonErr(
          `${actionPastTense}, but Auth account cleanup is pending reconciliation.`,
          502,
        );
      }

      const { error: completeUpdateErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "completed",
          error_message: null,
          updated_at: new Date().toISOString(),
        })
        .eq("house_id", houseId)
        .eq("auth_user_id", authUserId)
        .eq("reason", reason)
        .neq("status", "completed");
      if (completeUpdateErr) {
        console.error(
          `pending_auth_cleanups completion update failed (${reason}):`,
          completeUpdateErr.code,
        );
      }

      return jsonOk({
        message: successMessage,
        house_id: houseId,
        auth_cleanup_status: "completed",
      });
    }

    // Fallback retry check: strictly scoped by house_id AND operation reason.
    const { data: pendingCleanup, error: pendingLookupErr } = await adminClient
      .from("pending_auth_cleanups")
      .select("id, auth_user_id, attempts")
      .eq("house_id", houseId)
      .eq("reason", reason)
      .neq("status", "completed")
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    if (pendingLookupErr) {
      console.error(
        `pending_auth_cleanups fallback lookup failed (${reason}):`,
        pendingLookupErr.code,
      );
      return jsonErr(
        `${actionPastTense}, but Auth account cleanup is pending reconciliation.`,
        502,
      );
    }

    if (!pendingCleanup) {
      return jsonOk({
        message: isStaffProtected
          ? `${actionPastTense}; Auth account cleanup skipped to protect shared identity`
          : successMessage,
        house_id: houseId,
        auth_cleanup_status: isStaffProtected
          ? "skipped_protected_identity"
          : "completed",
      });
    }

    const protection = await checkAuthIdentityProtection(
      pendingCleanup.auth_user_id,
    );
    if ("error" in protection) {
      const { error: failUpdateErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "failed",
          error_message: protection.error,
          attempts: (pendingCleanup.attempts || 0) + 1,
          last_attempt_at: new Date().toISOString(),
          updated_at: new Date().toISOString(),
        })
        .eq("id", pendingCleanup.id);
      if (failUpdateErr) {
        console.error(
          `pending_auth_cleanups fallback error update failed (${reason}):`,
          failUpdateErr.code,
        );
      }

      return jsonErr(
        `${actionPastTense}, but Auth account cleanup is pending reconciliation.`,
        502,
      );
    }

    if (protection.protected) {
      const { error: skipUpdateErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "completed",
          error_message: "skipped_protected_identity",
          updated_at: new Date().toISOString(),
        })
        .eq("id", pendingCleanup.id);
      if (skipUpdateErr) {
        console.error(
          `pending_auth_cleanups fallback skip update failed (${reason}):`,
          skipUpdateErr.code,
        );
        return jsonErr(
          `${actionPastTense} and shared Auth identity preserved, but cleanup status reconciliation failed.`,
          502,
        );
      }

      return jsonOk({
        message: `${actionPastTense}; Auth account cleanup skipped to protect shared identity`,
        house_id: houseId,
        auth_cleanup_status: "skipped_protected_identity",
      });
    }

    const { error: retryAuthErr } = await adminClient.auth.admin.deleteUser(
      pendingCleanup.auth_user_id,
    );
    if (
      retryAuthErr &&
      !retryAuthErr.message?.toLowerCase().includes("not found")
    ) {
      const { error: failUpdateErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "failed",
          error_message: retryAuthErr.message,
          attempts: (pendingCleanup.attempts || 0) + 1,
          last_attempt_at: new Date().toISOString(),
          updated_at: new Date().toISOString(),
        })
        .eq("id", pendingCleanup.id);
      if (failUpdateErr) {
        console.error(
          `pending_auth_cleanups fallback fail update failed (${reason}):`,
          failUpdateErr.code,
        );
      }

      return jsonErr(
        `${actionPastTense}, but Auth account cleanup is pending reconciliation.`,
        502,
      );
    }

    const { error: completeUpdateErr } = await adminClient
      .from("pending_auth_cleanups")
      .update({
        status: "completed",
        error_message: null,
        updated_at: new Date().toISOString(),
      })
      .eq("id", pendingCleanup.id);
    if (completeUpdateErr) {
      console.error(
        `pending_auth_cleanups fallback completion update failed (${reason}):`,
        completeUpdateErr.code,
      );
    }

    return jsonOk({
      message: successMessage,
      house_id: houseId,
      auth_cleanup_status: "completed",
    });
  };

  const updateProcessingCleanupJob = async (
    jobId: string,
    expectedAttempts: number,
    nextStatus: "completed" | "failed",
    errorMessage: string | null,
  ): Promise<{ updated: boolean; error: { code?: string | null } | null }> => {
    const { data: updatedJob, error } = await adminClient
      .from("pending_auth_cleanups")
      .update({
        status: nextStatus,
        error_message: errorMessage,
        updated_at: new Date().toISOString(),
      })
      .eq("id", jobId)
      .eq("attempts", expectedAttempts)
      .eq("status", "processing")
      .select("id")
      .maybeSingle();

    return { updated: Boolean(updatedJob), error };
  };

  const deleteAuthUserAndCheckResult = async (
    authUserId: string,
  ): Promise<{ isPurged: true } | { isPurged: false; safeAuthErrorCode: string }> => {
    const { error: delAuthErr } = await adminClient.auth.admin.deleteUser(
      authUserId,
    );

    if (!delAuthErr) {
      return { isPurged: true };
    }

    const authErrorCode =
      typeof (delAuthErr as any)?.code === "string"
        ? (delAuthErr as any).code.toLowerCase().trim()
        : "";

    // Reliable structured evidence: HTTP 404 from Supabase Auth with code 'user_not_found'
    if (delAuthErr.status === 404 && authErrorCode === "user_not_found") {
      return { isPurged: true };
    }

    return {
      isPurged: false,
      safeAuthErrorCode:
        authErrorCode ||
        (delAuthErr.status ? `auth_${delAuthErr.status}` : "auth_error"),
    };
  };

  const verifyRegistrationCompensationState = async (
    authUserId: string,
    expectedHouseId: string | null | undefined,
  ): Promise<
    | { kind: "already_deleted" }
    | { kind: "protected" }
    | { kind: "error" }
    | { kind: "verified"; opUuid: string; opErrorCode: string | null }
  > => {
    const { data: phoneRows, error: phoneErr } = await adminClient
      .from("user_phone_identities")
      .select("user_id")
      .eq("user_id", authUserId)
      .limit(1);

    if (phoneErr) {
      console.error(
        "claim_compensation phone identity check failed, code:",
        phoneErr.code,
      );
      return { kind: "error" };
    }
    if ((phoneRows?.length ?? 0) > 0) {
      return { kind: "protected" };
    }

    const { data: authData, error: authErr } =
      await adminClient.auth.admin.getUserById(authUserId);
    if (authErr) {
      const authErrorCode =
        typeof (authErr as any)?.code === "string"
          ? (authErr as any).code.toLowerCase().trim()
          : "";
      if (authErr.status === 404 && authErrorCode === "user_not_found") {
        return { kind: "already_deleted" };
      }
      console.error(
        "claim_compensation Auth user check failed, status:",
        authErr.status ?? "unknown",
      );
      return { kind: "error" };
    }

    const authUser = authData?.user;
    if (!authUser) {
      return { kind: "error" };
    }

    const metadata = authUser.user_metadata as Record<string, unknown> | undefined;
    const opUuid =
      typeof metadata?.registration_operation_uuid === "string"
        ? metadata.registration_operation_uuid.trim()
        : "";
    const claimType =
      typeof metadata?.claim_type === "string" ? metadata.claim_type : "";
    const authEmail =
      typeof authUser.email === "string" ? authUser.email.toLowerCase() : "";

    if (
      claimType !== "public_unverified" ||
      !UUID_RE.test(opUuid) ||
      !authEmail.endsWith("@accounts.ramapuram-mahall.local")
    ) {
      console.error(
        "claim_compensation safety check: Auth account does not match an unverified registration compensation account",
      );
      return { kind: "protected" };
    }

    const [
      { data: opRow, error: opErr },
      { data: completedOps, error: completedOpsErr },
    ] = await Promise.all([
      adminClient
        .from("household_registration_operations")
        .select("operation_uuid, status, house_id, auth_user_id, error_code")
        .eq("operation_uuid", opUuid)
        .maybeSingle<{
          operation_uuid: string;
          status: string;
          house_id: string | null;
          auth_user_id: string | null;
          error_code: string | null;
        }>(),
      adminClient
        .from("household_registration_operations")
        .select("operation_uuid, status, house_id")
        .eq("auth_user_id", authUserId)
        .limit(5),
    ]);

    if (opErr || completedOpsErr) {
      console.error(
        "claim_compensation operation lookup failed, code:",
        opErr?.code ?? completedOpsErr?.code ?? "query_error",
      );
      return { kind: "error" };
    }

    if (
      (completedOps ?? []).some(
        (row) => row.status === "completed" || row.house_id !== null,
      )
    ) {
      return { kind: "protected" };
    }

    if (
      !opRow ||
      opRow.house_id !== null ||
      opRow.status === "completed" ||
      opRow.status === "compensated" ||
      (opRow.auth_user_id !== null && opRow.auth_user_id !== authUserId)
    ) {
      return { kind: "protected" };
    }

    if (expectedHouseId) {
      const regPhone =
        typeof metadata?.phone_number === "string"
          ? metadata.phone_number.trim()
          : "";
      const { data: houseRow, error: houseErr } = await adminClient
        .from("houses")
        .select("id, status, phone_number")
        .eq("id", expectedHouseId)
        .maybeSingle<{
          id: string;
          status: string;
          phone_number: string | null;
        }>();

      if (houseErr) {
        console.error(
          "claim_compensation house verification failed, code:",
          houseErr.code,
        );
        return { kind: "error" };
      }

      if (houseRow && regPhone && houseRow.phone_number === regPhone) {
        return { kind: "protected" };
      }
    }

    return {
      kind: "verified",
      opUuid: opRow.operation_uuid,
      opErrorCode: opRow.error_code ?? null,
    };
  };

  const processClaimedAuthCleanup = async (
    committeeMemberId: string,
    claimResult: {
      claimed: boolean;
      already_completed: boolean;
      job_id?: string;
      auth_user_id?: string;
      attempts?: number;
      message?: string;
    },
  ): Promise<Response> => {
    if (claimResult.already_completed) {
      return jsonOk({
        message: "Committee account permanently removed",
        has_household_account: false,
        committee_member_id: committeeMemberId,
        status: "completed",
      });
    }

    if (
      !claimResult.claimed ||
      !claimResult.job_id ||
      !claimResult.auth_user_id ||
      typeof claimResult.attempts !== "number"
    ) {
      return jsonErr(
        claimResult.message ||
          "Auth cleanup is actively processing or no claimable job exists.",
        409,
      );
    }

    const protection = await checkAuthIdentityProtection(
      claimResult.auth_user_id,
    );
    if ("error" in protection) {
      const { updated, error: updateFailedErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "failed",
          "identity_check_failed",
        );

      if (updateFailedErr) {
        console.error(
          "cleanup identity-check fail status update failed, code:",
          updateFailedErr.code,
        );
      } else if (!updated) {
        console.error(
          "cleanup identity-check fail update: claim lease expired or superseded",
        );
      }

      return jsonErr(
        "Committee account removed, but Auth identity safety check failed. Please retry cleanup.",
        502,
      );
    }

    if (protection.protected) {
      const { updated, error: updateSkipErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          "skipped_protected_identity",
        );

      if (updateSkipErr) {
        console.error(
          "cleanup skip status update failed, code:",
          updateSkipErr.code,
        );
        return jsonErr(
          "Shared identity preserved, but Auth cleanup status reconciliation failed.",
          502,
        );
      }

      if (!updated) {
        console.error(
          "cleanup skip status update: claim lease expired or superseded",
        );
        return jsonErr(
          "Shared identity preserved, but Auth cleanup lease expired before status reconciliation could be recorded. Please retry.",
          502,
        );
      }

      return jsonOk({
        message:
          "Committee access removed. Auth account cleanup skipped to protect a shared identity.",
        has_household_account: protection.hasHouseholdMapping,
        committee_member_id: committeeMemberId,
        status: "skipped_protected_identity",
        attempts: claimResult.attempts,
      });
    }

    const purgeResult = await deleteAuthUserAndCheckResult(
      claimResult.auth_user_id,
    );

    if (purgeResult.isPurged) {
      const { updated, error: updateCompleteErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          null,
        );

      if (updateCompleteErr) {
        console.error(
          "cleanup status update failed, code:",
          updateCompleteErr.code,
        );
        return jsonErr(
          "Committee account removed, but Auth cleanup status reconciliation failed.",
          502,
        );
      }

      if (!updated) {
        console.error(
          "cleanup status update: claim lease expired or superseded",
        );
        return jsonErr(
          "Committee account removed, but Auth cleanup lease expired before status reconciliation could be recorded. Please retry cleanup.",
          502,
        );
      }

      return jsonOk({
        message: "Committee account permanently removed",
        has_household_account: false,
        committee_member_id: committeeMemberId,
        status: "completed",
        attempts: claimResult.attempts,
      });
    }

    const { updated, error: updateFailedErr } =
      await updateProcessingCleanupJob(
        claimResult.job_id,
        claimResult.attempts,
        "failed",
        purgeResult.safeAuthErrorCode,
      );

    if (updateFailedErr) {
      console.error(
        "cleanup status update failed, code:",
        updateFailedErr.code,
      );
    } else if (!updated) {
      console.error(
        "cleanup status update: failed claim lease expired or superseded",
      );
    }

    return jsonErr(
      "Committee account removed, but Auth cleanup failed. Please retry cleanup.",
      502,
    );
  };

  const processClaimedRegistrationCleanup = async (
    cleanupJobId: string,
    claimResult: {
      claimed: boolean;
      already_completed: boolean;
      not_found?: boolean;
      protected?: boolean;
      has_household_account?: boolean;
      job_id?: string;
      house_id?: string | null;
      auth_user_id?: string;
      attempts?: number;
      message?: string;
    },
  ): Promise<Response> => {
    if (claimResult.not_found) {
      return jsonErr("Cleanup job not found", 404);
    }

    if (claimResult.already_completed) {
      return jsonOk({
        message: "Registration Auth cleanup already completed",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        status: "completed",
      });
    }

    if (claimResult.protected) {
      return jsonOk({
        message:
          "Registration Auth cleanup skipped to protect an active or linked account.",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        has_household_account: Boolean(claimResult.has_household_account),
        status: "skipped_protected_identity",
        attempts: claimResult.attempts,
      });
    }

    if (
      !claimResult.claimed ||
      claimResult.job_id !== cleanupJobId ||
      !claimResult.auth_user_id ||
      typeof claimResult.attempts !== "number"
    ) {
      return jsonErr(
        claimResult.message ||
          "Auth cleanup is actively processing or no claimable job exists.",
        409,
      );
    }

    const protection = await checkAuthIdentityProtection(
      claimResult.auth_user_id,
    );
    if ("error" in protection) {
      await updateProcessingCleanupJob(
        claimResult.job_id,
        claimResult.attempts,
        "failed",
        "identity_check_failed",
      );
      return jsonErr(
        "Registration Auth identity safety check failed. Please retry cleanup.",
        502,
      );
    }

    if (protection.protected) {
      const { updated, error: updateSkipErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          "skipped_protected_identity",
        );

      if (updateSkipErr || !updated) {
        return jsonErr(
          "Shared identity preserved, but registration cleanup status reconciliation failed.",
          502,
        );
      }

      return jsonOk({
        message:
          "Registration Auth cleanup skipped to protect a linked household or staff identity.",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        has_household_account: protection.hasHouseholdMapping,
        status: "skipped_protected_identity",
        attempts: claimResult.attempts,
      });
    }

    const compState = await verifyRegistrationCompensationState(
      claimResult.auth_user_id,
      claimResult.house_id,
    );

    if (compState.kind === "error") {
      await updateProcessingCleanupJob(
        claimResult.job_id,
        claimResult.attempts,
        "failed",
        "compensation_check_failed",
      );
      return jsonErr(
        "Could not verify registration compensation conditions. Please retry cleanup.",
        502,
      );
    }

    if (compState.kind === "protected") {
      const { updated, error: updateSkipErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          "skipped_protected_identity",
        );

      if (updateSkipErr || !updated) {
        return jsonErr(
          "Account protected, but registration cleanup status reconciliation failed.",
          502,
        );
      }

      return jsonOk({
        message:
          "Registration Auth cleanup skipped because registration compensation conditions no longer apply.",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        status: "skipped_protected_identity",
        attempts: claimResult.attempts,
      });
    }

    if (compState.kind === "already_deleted") {
      const { updated, error: updateCompleteErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          null,
        );

      if (updateCompleteErr || !updated) {
        return jsonErr(
          "Orphaned Auth account is already absent, but cleanup status reconciliation failed. Please retry.",
          502,
        );
      }

      return jsonOk({
        message:
          "Registration Auth cleanup reconciled; orphaned Auth account was already removed.",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        status: "completed",
        attempts: claimResult.attempts,
      });
    }

    const purgeResult = await deleteAuthUserAndCheckResult(
      claimResult.auth_user_id,
    );

    if (purgeResult.isPurged) {
      const nextOpErrorCode =
        compState.opErrorCode === "compensation_delete_failed"
          ? "claim_rejected"
          : compState.opErrorCode;
      const { error: opReconcileErr } = await adminClient
        .from("household_registration_operations")
        .update({
          status: "compensated",
          error_code: nextOpErrorCode,
          updated_at: new Date().toISOString(),
        })
        .eq("operation_uuid", compState.opUuid)
        .neq("status", "completed")
        .is("house_id", null);

      if (opReconcileErr) {
        console.error(
          "claim_compensation operation reconciliation failed, code:",
          opReconcileErr.code,
        );
      }

      const { updated, error: updateCompleteErr } =
        await updateProcessingCleanupJob(
          claimResult.job_id,
          claimResult.attempts,
          "completed",
          null,
        );

      if (updateCompleteErr || !updated) {
        return jsonErr(
          "Orphaned Auth account was deleted, but cleanup status reconciliation failed. Please retry.",
          502,
        );
      }

      return jsonOk({
        message: "Registration Auth cleanup completed.",
        reason: "claim_compensation",
        cleanup_job_id: cleanupJobId,
        status: "completed",
        attempts: claimResult.attempts,
      });
    }

    const { updated, error: updateFailedErr } =
      await updateProcessingCleanupJob(
        claimResult.job_id,
        claimResult.attempts,
        "failed",
        purgeResult.safeAuthErrorCode,
      );

    if (updateFailedErr) {
      console.error(
        "claim_compensation status update failed, code:",
        updateFailedErr.code,
      );
    } else if (!updated) {
      console.error(
        "claim_compensation status update: failed claim lease expired or superseded",
      );
    }

    return jsonErr(
      "Registration Auth cleanup failed. Please retry cleanup.",
      502,
    );
  };

  // Dispatch staff actions only after resolving an active staff profile.
  switch (action) {
    // AUTHENTICATED PROFILE FOR STAFF ROLE ROUTING
    case "profile": {
      return jsonOk({
        profile: {
          id: caller.id,
          name: caller.name,
          role: caller.role,
        },
      });
    }

    case "dashboard_summary": {
      const [
        { count: activeHouseholds, error: activeHouseholdsErr },
        { count: pendingHouseholds, error: pendingHouseholdsErr },
        { count: approvedHouseholds, error: approvedHouseholdsErr },
        { count: totalMembers, error: totalMembersErr },
        { count: totalOfficialHouses, error: totalOfficialHousesErr },
        { count: unclaimedHouses, error: unclaimedHousesErr },
      ] = await Promise.all([
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .in("status", ["draft", "pending", "approved"]),
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .eq("status", "pending")
          .eq("is_approved", false),
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .eq("status", "approved")
          .eq("is_approved", true),
        adminClient.from("members").select("id", { count: "exact", head: true }),
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .neq("status", "archived"),
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .eq("status", "unclaimed"),
      ]);
      const summaryErrors = [
        activeHouseholdsErr,
        pendingHouseholdsErr,
        approvedHouseholdsErr,
        totalMembersErr,
        totalOfficialHousesErr,
        unclaimedHousesErr,
      ];
      if (summaryErrors.some((error) => error !== null)) {
        console.error(
          "staff dashboard summary failed:",
          summaryErrors.find((error) => error !== null)?.code,
        );
        return jsonErr("Failed to retrieve dashboard summary", 500);
      }

      const summary: Record<string, number> = {
        total_households: activeHouseholds ?? 0,
        pending_households: pendingHouseholds ?? 0,
        approved_households: approvedHouseholds ?? 0,
        total_members: totalMembers ?? 0,
        total_official_houses: totalOfficialHouses ?? 0,
        unclaimed_houses: unclaimedHouses ?? 0,
      };
      const { count: committeeAccounts, error: committeeAccountsErr } =
        await adminClient
          .from("committee_members")
          .select("id", { count: "exact", head: true })
          .eq("role", "committee");
      if (committeeAccountsErr) {
        console.error(
          "staff dashboard committee account count failed:",
          committeeAccountsErr.code,
        );
        return jsonErr("Failed to retrieve dashboard summary", 500);
      }
      summary.committee_accounts = committeeAccounts ?? 0;
      return jsonOk({ summary });
    }

    // HOUSEHOLD AND MEMBER MANAGEMENT (active admin or committee member)
    case "remove_household": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr("Forbidden: only active staff can remove households", 403);
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (
        !houseId ||
        houseId.length > 128 ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
          houseId,
        )
      ) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const { data: releaseResult, error: removeErr } = await adminClient.rpc(
        "release_household_claim",
        { p_target_house_id: houseId },
      );
      if (removeErr) {
        return mapHouseholdMutationRpcError(
          "staff remove household",
          "Failed to remove household",
          removeErr,
        );
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "remove_household",
        summary: "Released household claim",
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof releaseResult?.mahall_house_number === "string"
            ? releaseResult.mahall_house_number
            : null,
      });

      return await cleanupHouseholdOrArchiveAuth({
        houseId,
        reason: "household_removal",
        authUserId: releaseResult?.auth_user_id,
        shouldDeleteAuthUser: Boolean(releaseResult?.should_delete_auth_user),
        isStaffProtected: Boolean(releaseResult?.is_staff),
        actionPastTense: "Household claim released",
        successMessage: "Household claim released successfully",
      });
    }

    case "archive_house": {
      if (!isAdmin) {
        return jsonErr("Forbidden: only admins can archive official houses", 403);
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (
        !houseId ||
        houseId.length > 128 ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
          houseId,
        )
      ) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const { data: archiveResult, error: archiveErr } = await adminClient.rpc(
        "archive_house_safely",
        { p_target_house_id: houseId },
      );
      if (archiveErr) {
        return mapHouseholdMutationRpcError(
          "staff archive house",
          "Failed to archive household",
          archiveErr,
        );
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "archive_house",
        summary: "Archived official house",
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof archiveResult?.mahall_house_number === "string"
            ? archiveResult.mahall_house_number
            : null,
      });

      const releaseDetails = archiveResult?.release_details;
      return await cleanupHouseholdOrArchiveAuth({
        houseId,
        reason: "house_archived",
        authUserId: releaseDetails?.auth_user_id,
        shouldDeleteAuthUser: Boolean(releaseDetails?.should_delete_auth_user),
        isStaffProtected: Boolean(releaseDetails?.is_staff),
        actionPastTense: "Household archived",
        successMessage: "Household archived successfully",
      });
    }

    case "approve_household": {
      if (!caller.is_active || !callerUser?.id || (!isAdmin && caller.role !== "committee")) {
        return jsonErr("Forbidden: only active staff can approve households", 403);
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
          houseId,
        )
      ) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const { data: approveResult, error: approveErr } = await adminClient.rpc(
        "staff_approve_household",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
        },
      );

      if (approveErr) {
        const errCode =
          typeof approveErr.code === "string" ? approveErr.code.trim() : "unknown";
        const rawMsg =
          typeof approveErr.message === "string" ? approveErr.message.trim() : "";
        let parsedDetails: Record<string, unknown> | null = null;
        if (typeof approveErr.details === "string" && approveErr.details.trim().startsWith("{")) {
          try {
            const parsed = JSON.parse(approveErr.details);
            if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
              parsedDetails = parsed as Record<string, unknown>;
            }
          } catch (_) {
            // Ignore unparseable detail text
          }
        }
        console.error("staff approve household rpc error:", {
          house_id: houseId,
          code: errCode,
        });
        if (errCode === "42501") {
          return jsonErr("Forbidden: only active staff can approve households", 403);
        }
        if (errCode === "P0002") {
          return jsonErr("Household not found", 404);
        }
        if (errCode === "40001" || errCode === "40P01") {
          return jsonErr(
            "Household state changed concurrently. Reload the household and try again.",
            409,
            {},
            { conflict: true, retryable: true },
          );
        }
        if (errCode === "22023") {
          return jsonErr(
            rawMsg || "Household must be complete before approval.",
            409,
            {},
            {
              code: "INCOMPLETE_HOUSEHOLD",
              reason: "incomplete_household",
              completeness: parsedDetails,
              missing_fields: parsedDetails?.missing_fields ?? null,
            },
          );
        }
        if (errCode === "P0004") {
          return jsonErr(
            rawMsg || "Household must be pending review before it can be approved",
            409,
            {},
            { reason: "invalid_status" },
          );
        }
        return jsonErr("Failed to approve household", 500);
      }

      const payload = (approveResult ?? {}) as Record<string, unknown>;
      const approvedHouse = (payload.household ?? {}) as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "approve_household",
        summary: "Approved household",
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof approvedHouse.mahall_house_number === "string"
            ? approvedHouse.mahall_house_number
            : null,
        metadata: {
          status:
            typeof approvedHouse.status === "string"
              ? approvedHouse.status
              : "approved",
        },
      });
      return jsonOk({
        household: payload.household ?? null,
        completeness: payload.completeness ?? null,
      });
    }

    case "designate_approved_existing_head": {
      if (!caller.is_active || !callerUser?.id || (!isAdmin && caller.role !== "committee")) {
        return designationError(
          DESIGNATION_ERROR_CODES.unauthorized,
          403,
          {},
          jsonErr,
        );
      }

      if (
        Object.prototype.hasOwnProperty.call(body, "staff_user_id") ||
        Object.prototype.hasOwnProperty.call(body, "p_staff_user_id")
      ) {
        return designationError(
          DESIGNATION_ERROR_CODES.invalidRequest,
          400,
          {},
          jsonErr,
        );
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!UUID_RE.test(houseId)) {
        return designationError(
          DESIGNATION_ERROR_CODES.invalidRequest,
          400,
          {},
          jsonErr,
        );
      }

      const memberId =
        typeof body.member_id === "string" ? body.member_id.trim() : "";
      if (!UUID_RE.test(memberId)) {
        return designationError(
          DESIGNATION_ERROR_CODES.invalidRequest,
          400,
          {},
          jsonErr,
        );
      }

      const parsedRowVersion = parseRequiredRowVersion(
        body.expected_member_row_version,
        "expected_member_row_version",
      );
      if (!parsedRowVersion.ok) {
        return designationError(
          DESIGNATION_ERROR_CODES.invalidRequest,
          400,
          {},
          jsonErr,
        );
      }

      const { data: designationResult, error: designationErr } =
        await adminClient.rpc("staff_designate_approved_existing_head", {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
          p_member_id: memberId,
          p_expected_member_row_version: parsedRowVersion.value,
        });

      if (designationErr) {
        return mapDesignationRpcError(designationErr, jsonErr);
      }

      const payload = (designationResult ?? {}) as Record<string, unknown>;
      const designatedHouse = (payload.household ?? {}) as Record<string, unknown>;
      const designatedMember = (payload.member ?? {}) as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "member",
        action: "designate_approved_existing_head",
        summary: "Designated existing member as Household Head",
        target_type: "member",
        target_id: memberId,
        target_label:
          typeof designatedMember.full_name === "string"
            ? designatedMember.full_name
            : typeof designatedHouse.mahall_house_number === "string"
            ? designatedHouse.mahall_house_number
            : null,
        metadata: {
          house_id: houseId,
          house_number:
            typeof designatedHouse.mahall_house_number === "string"
              ? designatedHouse.mahall_house_number
              : null,
        },
      });
      return jsonOk({
        member: payload.member ?? null,
        details: payload.details ?? null,
        household: payload.household ?? null,
        completeness: payload.completeness ?? null,
      });
    }

    case "transfer_household_head": {
      const transferResponse = await handleTransferHouseholdHeadAction(
        adminClient as unknown as Pick<AdminClientForHeadTransfer, "rpc">,
        caller,
        callerUser,
        body,
        { jsonOk, jsonErr },
      );
      if (transferResponse.status >= 200 && transferResponse.status < 300) {
        const transferHouseId =
          typeof body.house_id === "string" ? body.house_id.trim() : null;
        const transferNewHeadId =
          typeof body.new_head_member_id === "string"
            ? body.new_head_member_id.trim()
            : null;
        await recordCommitteeActivity(adminClient, caller, callerUser, {
          category: "member",
          action: "transfer_household_head",
          summary:
            typeof body.previous_head_member_id === "string" &&
            body.previous_head_member_id.trim()
              ? "Transferred Household Head"
              : "Designated first Household Head",
          target_type: "house",
          target_id: transferHouseId,
          metadata: {
            new_head_member_id: transferNewHeadId,
            previous_head_new_relation:
              typeof body.previous_head_new_relation === "string"
                ? body.previous_head_new_relation.trim()
                : null,
          },
        });
      }
      return transferResponse;
    }

    case "add_legacy_approved_head":
    case "add_legacy_approved_family_member": {
      const requireHead = action === "add_legacy_approved_head";
      const rpcName = requireHead
        ? "staff_add_legacy_approved_head_member"
        : "staff_add_legacy_approved_family_member";
      if (!caller.is_active || !callerUser?.id || (!isAdmin && caller.role !== "committee")) {
        return jsonErr(
          requireHead
            ? "Forbidden: only active staff can add a legacy Household Head"
            : "Forbidden: only active staff can add a legacy family member",
          403,
        );
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!houseId || !UUID_RE.test(houseId)) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const parsedRowVersion = parseRequiredRowVersion(body.expected_row_version);
      if (!parsedRowVersion.ok) {
        return jsonErr(parsedRowVersion.error, 400);
      }

      if (
        body.replace_existing_head !== undefined &&
        body.replace_existing_head !== null &&
        typeof body.replace_existing_head !== "boolean"
      ) {
        return jsonErr("'replace_existing_head' must be a boolean", 400);
      }
      const replaceExistingHead = body.replace_existing_head === true;
      if (!requireHead && replaceExistingHead) {
        return jsonErr(
          "'replace_existing_head' is only supported when adding a Household Head",
          400,
        );
      }

      const parsedMember = validateAndSanitizeLegacyMemberPayload(body.member, {
        requireHead,
      });
      if (!parsedMember.ok) {
        return jsonErr(parsedMember.error, 400);
      }

      const rpcParams: Record<string, unknown> = {
        p_staff_user_id: callerUser.id,
        p_house_id: houseId,
        p_expected_details_row_version: parsedRowVersion.value,
        p_member_payload: parsedMember.payload,
      };
      if (requireHead) {
        rpcParams.p_replace_existing_head = replaceExistingHead;
      }

      const { data: insertResult, error: insertErr } = await adminClient.rpc(
        rpcName,
        rpcParams,
      );

      if (insertErr) {
        return mapLegacyMemberInsertRpcError(
          action,
          houseId,
          requireHead,
          insertErr,
          jsonErr,
        );
      }

      const payload = (insertResult ?? {}) as Record<string, unknown>;
      const insertedMember = (payload.member ?? {}) as Record<string, unknown>;
      const insertedHouse = (payload.household ?? {}) as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "member",
        action: action,
        summary: requireHead
          ? "Added legacy approved Household Head member"
          : "Added legacy approved family member",
        target_type: "member",
        target_id:
          typeof insertedMember.id === "string" ? insertedMember.id : null,
        target_label:
          typeof insertedMember.full_name === "string"
            ? insertedMember.full_name
            : typeof insertedHouse.mahall_house_number === "string"
            ? insertedHouse.mahall_house_number
            : null,
        metadata: {
          house_id: houseId,
          house_number:
            typeof insertedHouse.mahall_house_number === "string"
              ? insertedHouse.mahall_house_number
              : null,
          replace_existing_head: replaceExistingHead,
        },
      });
      return jsonOk({
        member: payload.member ?? null,
        details: payload.details ?? null,
        household: payload.household ?? null,
        completeness: payload.completeness ?? null,
      });
    }

    case "reconcile_expected_member_count": {
      if (!caller.is_active || !callerUser?.id || (!isAdmin && caller.role !== "committee")) {
        return jsonErr(
          "Forbidden: only active staff can reconcile expected member counts",
          403,
        );
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!houseId || !UUID_RE.test(houseId)) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const rawCount = body.expected_member_count;
      if (
        typeof rawCount !== "number" ||
        !Number.isSafeInteger(rawCount) ||
        rawCount < 1 ||
        rawCount > MAX_EXPECTED_MEMBER_COUNT
      ) {
        return jsonErr(
          `'expected_member_count' must be a whole number from 1 to ${MAX_EXPECTED_MEMBER_COUNT}`,
          400,
        );
      }

      const parsedRowVersion = parseRequiredRowVersion(body.expected_row_version);
      if (!parsedRowVersion.ok) {
        return jsonErr(parsedRowVersion.error, 400);
      }

      const { data: recResult, error: recErr } = await adminClient.rpc(
        "staff_reconcile_legacy_expected_member_count",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
          p_expected_member_count: rawCount,
          p_expected_details_row_version: parsedRowVersion.value,
        },
      );

      if (recErr) {
        const errCode =
          typeof recErr.code === "string" ? recErr.code.trim() : "unknown";
        const rawMsg =
          typeof recErr.message === "string" ? recErr.message.trim() : "";
        console.error("reconcile_expected_member_count rpc error:", {
          house_id: houseId,
          code: errCode,
        });
        if (errCode === "42501") {
          return jsonErr("Forbidden", 403);
        }
        if (errCode === "P0002") {
          return jsonErr("Household or household details record was not found.", 404);
        }
        if (errCode === "40001" || errCode === "40P01") {
          return jsonErr(
            rawMsg || "Household changed concurrently. Reload and try again.",
            409,
            {},
            { conflict: errCode === "40001", retryable: true },
          );
        }
        if (errCode === "22023" || errCode === "22003") {
          return jsonErr(rawMsg || "Invalid expected_member_count value.", 400);
        }
        if (errCode === "P0004") {
          return jsonErr(
            rawMsg || "Expected member count cannot be reconciled for this household.",
            409,
          );
        }
        return jsonErr("Failed to reconcile expected member count", 500);
      }

      const payload = (recResult ?? {}) as Record<string, unknown>;
      const reconciledHouse = (payload.household ?? {}) as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "reconcile_expected_member_count",
        summary: `Reconciled expected member count to ${rawCount}`,
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof reconciledHouse.mahall_house_number === "string"
            ? reconciledHouse.mahall_house_number
            : null,
        metadata: {
          expected_member_count: rawCount,
        },
      });
      return jsonOk({
        details: payload.details ?? null,
        household: payload.household ?? null,
        completeness: payload.completeness ?? null,
      });
    }

    case "submit_household": {
      if (!caller.is_active || !callerUser?.id || (!isAdmin && caller.role !== "committee")) {
        return jsonErr("Forbidden: only active staff can submit households", 403);
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
          houseId,
        )
      ) {
        return jsonErr("'house_id' must be a valid household UUID", 400);
      }

      const { data: submitResult, error: submitErr } = await adminClient.rpc(
        "staff_submit_household",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
        },
      );
      if (submitErr) {
        const errCode =
          typeof submitErr.code === "string" ? submitErr.code.trim() : "unknown";
        console.error("staff submit household rpc error:", {
          house_id: houseId,
          code: errCode,
        });
        if (errCode === "42501") {
          return jsonErr("Forbidden: only active staff can submit households", 403);
        }
        if (errCode === "P0002") {
          return jsonErr("Household not found", 404);
        }
        if (errCode === "40001" || errCode === "40P01") {
          return jsonErr(
            "Household changed concurrently. Please reload and try again.",
            409,
          );
        }
        if (errCode === "P0004") {
          return jsonErr("Only unapproved draft households can be submitted", 409);
        }
        if (errCode === "22023") {
          return jsonErr(
            typeof submitErr.message === "string" && submitErr.message.trim()
              ? submitErr.message.trim()
              : "Household is missing required information before submitting",
            400,
          );
        }
        return jsonErr("Failed to submit household for approval", 500);
      }

      const payload = (submitResult ?? {}) as Record<string, unknown>;
      const submittedHouse = (payload.household ?? {}) as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "submit_household",
        summary: "Submitted household for review",
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof submittedHouse.mahall_house_number === "string"
            ? submittedHouse.mahall_house_number
            : null,
      });
      return jsonOk({
        household: payload.household ?? null,
        completeness: payload.completeness ?? null,
      });
    }

    case "list_households": {
      const search =
        typeof body.search === "string" ? body.search.trim() : "";
      if (search.length > 100 || /[(),%"\\]/.test(search)) {
        return jsonErr("Search contains unsupported characters", 400);
      }
      const statusFilter =
        typeof body.status_filter === "string"
          ? body.status_filter.trim()
          : "all";
      if (!["all", "active", "pending", "approved", "unclaimed", "draft"].includes(statusFilter)) {
        return jsonErr("'status_filter' is invalid", 400);
      }
      const requestedLimit =
        typeof body.limit === "number" && Number.isInteger(body.limit)
          ? body.limit
          : 50;
      const limit = Math.min(Math.max(requestedLimit, 1), 100);
      const requestedOffset =
        typeof body.offset === "number" && Number.isInteger(body.offset)
          ? body.offset
          : 0;
      const offset = Math.max(requestedOffset, 0);

      let householdQuery = adminClient
        .from("houses")
        .select("id, mahall_house_number, status, is_approved, claimed_at, mahall_ward_number, locality", {
          count: "exact",
        })
        .order("mahall_house_number", { ascending: true })
        .range(offset, offset + limit - 1);
      if (search) {
        householdQuery = householdQuery.ilike(
          "mahall_house_number",
          `%${search}%`,
        );
      }
      if (statusFilter === "all" || statusFilter === "active") {
        householdQuery = householdQuery.in("status", ["draft", "pending", "approved"]);
      } else if (statusFilter === "draft") {
        householdQuery = householdQuery.eq("status", "draft");
      } else if (statusFilter === "pending") {
        householdQuery = householdQuery
          .eq("status", "pending")
          .eq("is_approved", false);
      } else if (statusFilter === "approved") {
        householdQuery = householdQuery
          .eq("status", "approved")
          .eq("is_approved", true);
      } else if (statusFilter === "unclaimed") {
        householdQuery = householdQuery.eq("status", "unclaimed");
      }
      const { data: houses, error: housesErr, count } = await householdQuery;
      if (housesErr) {
        console.error("staff list households:", housesErr.message);
        return jsonErr("Failed to retrieve household records", 500);
      }

      const householdIds = (houses ?? []).map((house) => house.id);
      if (householdIds.length === 0) {
        return jsonOk({ households: [], total: count ?? 0 });
      }

      const [{ data: details, error: detailsErr }, { data: memberRows, error: membersErr }] =
        await Promise.all([
          adminClient
            .from("house_details")
            .select(
              "id, house_id, mahall_house_number, head_name, father_name, father_alive, house_name, mahall_ward_number, locality, phone_number, whatsapp_number, house_type, ration_card_type, expected_member_count",
            )
            .in("house_id", householdIds),
          adminClient
            .from("members")
            .select("house_id")
            .in("house_id", householdIds),
        ]);
      if (detailsErr || membersErr) {
        console.error(
          "staff list household details:",
          detailsErr?.message ?? membersErr?.message,
        );
        return jsonErr("Failed to retrieve household details", 500);
      }

      const detailsByHouseId = new Map<string, Record<string, unknown>>();
      for (const row of details ?? []) {
        if (!detailsByHouseId.has(row.house_id)) {
          detailsByHouseId.set(row.house_id, row);
        }
      }
      const memberCounts = new Map<string, number>();
      for (const row of memberRows ?? []) {
        memberCounts.set(
          row.house_id,
          (memberCounts.get(row.house_id) ?? 0) + 1,
        );
      }
      return jsonOk({
        households: (houses ?? []).map((house) => ({
          ...house,
          details: detailsByHouseId.get(house.id) ?? null,
          member_count: memberCounts.get(house.id) ?? 0,
        })),
        total: count ?? 0,
      });
    }

    case "get_household": {
      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!houseId) return jsonErr("'house_id' is required", 400);

      const [
        { data: house, error: houseErr },
        { data: details, error: detailsErr },
        { data: members, error: membersErr },
        { data: completeness, error: completenessErr },
      ] = await Promise.all([
        adminClient
          .from("houses")
          .select(
            "id, mahall_house_number, status, is_approved, mahall_ward_number, locality",
          )
          .eq("id", houseId)
          .maybeSingle(),
        adminClient
          .from("house_details")
          .select(HOUSE_DETAILS_SELECT_COLUMNS)
          .eq("house_id", houseId)
          .limit(1)
          .maybeSingle(),
        adminClient
          .from("members")
          .select(MEMBER_SELECT_COLUMNS)
          .eq("house_id", houseId)
          .order("created_at", { ascending: true }),
        adminClient.rpc("staff_get_household_completeness", {
          p_house_id: houseId,
        }),
      ]);
      if (houseErr || detailsErr || membersErr) {
        console.error(
          "staff get household:",
          houseErr?.message ?? detailsErr?.message ?? membersErr?.message,
        );
        return jsonErr("Failed to retrieve household details", 500);
      }
      if (completenessErr) {
        console.error("staff get household completeness:", {
          house_id: houseId,
          code: completenessErr.code ?? "unknown",
        });
      }
      if (!house) return jsonErr("Household not found", 404);
      return jsonOk({
        household: house,
        details,
        members: members ?? [],
        completeness: completeness ?? null,
      });
    }

    case "get_member": {
      const memberId =
        typeof body.member_id === "string" ? body.member_id.trim() : "";
      if (!memberId) return jsonErr("'member_id' is required", 400);
      const { data: member, error: memberErr } = await adminClient
        .from("members")
        .select(MEMBER_SELECT_COLUMNS)
        .eq("id", memberId)
        .maybeSingle();
      if (memberErr) {
        console.error("staff get member:", memberErr.message);
        return jsonErr("Failed to retrieve member record", 500);
      }
      if (!member) return jsonErr("Member not found", 404);
      const { data: house, error: houseErr } = await adminClient
        .from("houses")
        .select("id, mahall_house_number, status")
        .eq("id", member.house_id)
        .maybeSingle();
      if (houseErr) {
        console.error("staff get member household:", houseErr.message);
        return jsonErr("Failed to retrieve member's household", 500);
      }
      if (!house) return jsonErr("Member not found", 404);
      return jsonOk({ member, household: house });
    }

    case "save_house_details": {
      if (!caller.is_active || (!isAdmin && caller.role !== "committee")) {
        return jsonErr("Forbidden", 403);
      }

      for (const key of Object.keys(body)) {
        if (!ALLOWED_SAVE_HOUSE_DETAILS_TOP_KEYS.has(key)) {
          return jsonErr(
            `Protected or unexpected parameter '${key}' is not allowed`,
            400,
          );
        }
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!houseId || !UUID_RE.test(houseId)) {
        return jsonErr("Valid 'house_id' is required", 400);
      }

      const rawVersion = body.expected_row_version;
      if (
        typeof rawVersion !== "number" ||
        !Number.isSafeInteger(rawVersion) ||
        rawVersion < 1
      ) {
        return jsonErr(
          "Valid integer 'expected_row_version' is required",
          400,
        );
      }
      const expectedRowVersion = rawVersion;

      if (
        typeof body.updates !== "object" ||
        body.updates === null ||
        Array.isArray(body.updates)
      ) {
        return jsonErr("'updates' must be a JSON object", 400);
      }

      const rawUpdates = body.updates as Record<string, unknown>;
      const shapeCheck = validateHouseDetailsUpdatesShape(rawUpdates);
      if (!shapeCheck.ok) {
        return jsonErr(shapeCheck.error, 400);
      }

      const [
        { data: house, error: houseErr },
        { data: existingDetails, error: detailsErr },
      ] = await Promise.all([
        adminClient
          .from("houses")
          .select(
            "id, mahall_house_number, status, is_approved, mahall_ward_number, locality",
          )
          .eq("id", houseId)
          .maybeSingle(),
        adminClient
          .from("house_details")
          .select(HOUSE_DETAILS_SELECT_COLUMNS)
          .eq("house_id", houseId)
          .limit(1)
          .maybeSingle(),
      ]);

      if (houseErr || detailsErr) {
        console.error("save_house_details fetch error:", {
          house_id: houseId,
          house_err_code: houseErr?.code ?? null,
          details_err_code: detailsErr?.code ?? null,
        });
        return jsonErr("Failed to load target household details", 500);
      }
      if (!house) return jsonErr("Household not found", 404);

      const houseStatus =
        typeof house.status === "string" ? house.status : "";
      if (!EDITABLE_HOUSEHOLD_STATUSES.has(houseStatus)) {
        return jsonErr(
          "Household details cannot be edited in its current status.",
          409,
        );
      }
      if (!existingDetails) {
        return jsonErr(
          "Household details record does not exist yet for this household",
          404,
        );
      }

      const isDraftHousehold = houseStatus === "draft";
      const validation = validateAndSanitizeHouseDetailsUpdates(rawUpdates, {
        allowPartialDraft: isDraftHousehold,
      });
      if (!validation.ok) {
        return jsonErr(validation.error, 400);
      }
      const sanitizedUpdates = validation.updates;

      const currentVersion = Number(existingDetails.row_version);
      if (
        !Number.isSafeInteger(currentVersion) ||
        currentVersion !== expectedRowVersion
      ) {
        return jsonErr(
          "This household record was modified by someone else. Reload the latest details before saving again.",
          409,
          {},
          { conflict: true },
        );
      }

      const hasOwn = (obj: Record<string, unknown>, k: string) =>
        Object.prototype.hasOwnProperty.call(obj, k);

      const officialWard =
        typeof house.mahall_ward_number === "string" &&
          house.mahall_ward_number.trim()
          ? house.mahall_ward_number.trim()
          : null;
      const officialLocality =
        typeof house.locality === "string" && house.locality.trim()
          ? house.locality.trim()
          : null;
      const detailsWard =
        typeof existingDetails.mahall_ward_number === "string" &&
          existingDetails.mahall_ward_number.trim()
          ? existingDetails.mahall_ward_number.trim()
          : null;
      const detailsLocality =
        typeof existingDetails.locality === "string" &&
          existingDetails.locality.trim()
          ? existingDetails.locality.trim()
          : null;

      const hasWardUpdate = hasOwn(sanitizedUpdates, "mahall_ward_number");
      const hasLocalityUpdate = hasOwn(sanitizedUpdates, "locality");

      const effectiveWard = (
        hasWardUpdate
          ? sanitizedUpdates.mahall_ward_number
          : detailsWard ?? officialWard
      ) as string | null;
      const effectiveLocality = (
        hasLocalityUpdate
          ? sanitizedUpdates.locality
          : detailsLocality ?? officialLocality
      ) as string | null;

      if (hasLocalityUpdate && sanitizedUpdates.locality !== null) {
        const allowedForWard = effectiveWard
          ? LOCALITIES_BY_WARD[effectiveWard]
          : undefined;
        if (
          !allowedForWard ||
          !allowedForWard.includes(sanitizedUpdates.locality as string)
        ) {
          return jsonErr(
            effectiveWard
              ? `'locality' is not valid for Ward ${effectiveWard}`
              : "Select a valid 'mahall_ward_number' before setting 'locality'",
            400,
          );
        }
      } else if (
        hasWardUpdate &&
        !hasLocalityUpdate &&
        effectiveLocality !== null
      ) {
        if (!effectiveWard) {
          return jsonErr(
            "Clear 'locality' before clearing 'mahall_ward_number'",
            400,
          );
        }
        const allowedForWard = LOCALITIES_BY_WARD[effectiveWard] ?? [];
        if (!allowedForWard.includes(effectiveLocality)) {
          return jsonErr(
            `Existing locality '${effectiveLocality}' does not belong to Ward ${effectiveWard}; select a matching locality or clear it.`,
            400,
          );
        }
      }

      if (!isDraftHousehold) {
        const effectiveHeadName = hasOwn(sanitizedUpdates, "head_name")
          ? sanitizedUpdates.head_name
          : typeof existingDetails.head_name === "string"
          ? existingDetails.head_name.trim()
          : null;
        if (!effectiveHeadName) {
          return jsonErr("'head_name' is required", 400);
        }

        const effectiveHouseName = hasOwn(sanitizedUpdates, "house_name")
          ? sanitizedUpdates.house_name
          : typeof existingDetails.house_name === "string"
          ? existingDetails.house_name.trim()
          : null;
        if (!effectiveHouseName) {
          return jsonErr("'house_name' is required", 400);
        }

        const effectivePhone = hasOwn(sanitizedUpdates, "phone_number")
          ? sanitizedUpdates.phone_number
          : typeof existingDetails.phone_number === "string"
          ? normalisePhone(existingDetails.phone_number)
          : null;
        if (!effectivePhone) {
          return jsonErr(
            "'phone_number' must be a valid 10-digit Indian mobile number",
            400,
          );
        }
      }

      if (!callerUser?.id) {
        return jsonErr("Unauthorized", 401);
      }

      const { data: saveResult, error: saveErr } = await adminClient.rpc(
        "staff_save_house_details",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
          p_expected_row_version: expectedRowVersion,
          p_updates: sanitizedUpdates,
        },
      );

      if (saveErr) {
        const errCode =
          typeof saveErr.code === "string"
            ? saveErr.code.trim()
            : "unknown";
        const rawMsg =
          typeof saveErr.message === "string" ? saveErr.message.trim() : "";
        const isOfficialLockViolation = rawMsg.includes(
          "does not match official house",
        );
        console.error("save_house_details rpc error:", {
          house_id: houseId,
          expected_row_version: expectedRowVersion,
          code: errCode,
          official_lock_violation: isOfficialLockViolation,
        });
        if (errCode === "40001") {
          return jsonErr(
            "This household record was modified by someone else. Reload the latest details before saving again.",
            409,
            {},
            { conflict: true },
          );
        }
        if (errCode === "40P01") {
          return jsonErr(
            "The save hit temporary database contention. Please try again.",
            409,
            {},
            { retryable: true },
          );
        }
        if (errCode === "P0002") {
          return jsonErr(
            "Household or household details record was not found.",
            404,
          );
        }
        if (errCode === "42501") {
          return jsonErr("Forbidden", 403);
        }
        if (errCode === "23505") {
          return jsonErr(
            "This household contact phone number is already registered with another household.",
            409,
          );
        }
        if (errCode === "23514") {
          return jsonErr(
            "One or more household values violate allowed options.",
            400,
          );
        }
        if (errCode === "22023") {
          return jsonErr(
            rawMsg || "Invalid household field value supplied.",
            400,
          );
        }
        if (errCode === "P0004") {
          if (isOfficialLockViolation) {
            return jsonErr(
              "Submitted ward or locality does not match the official house ward/locality.",
              409,
            );
          }
          return jsonErr(
            rawMsg ||
              "Household details cannot be updated in its current state.",
            409,
          );
        }
        return jsonErr("Failed to save household details", 500);
      }

      const payload = (saveResult ?? {}) as Record<string, unknown>;
      const savedHouse = (payload.household ?? house) as Record<string, unknown>;
      const changedDetailFields = Object.keys(sanitizedUpdates);
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "household",
        action: "save_house_details",
        summary: "Updated household details",
        target_type: "house",
        target_id: houseId,
        target_label:
          typeof savedHouse.mahall_house_number === "string"
            ? savedHouse.mahall_house_number
            : null,
        metadata: {
          changed_fields: changedDetailFields,
          field_count: changedDetailFields.length,
          transitioned_to_pending: payload.transitioned_to_pending === true,
        },
      });
      return jsonOk({
        details: payload.details ?? null,
        household: payload.household ?? house,
        household_status: payload.household_status ?? null,
        previous_status: payload.previous_status ?? null,
        transitioned_to_pending: payload.transitioned_to_pending === true,
        completeness: payload.completeness ?? null,
      });
    }

    case "save_member": {
      if (isAdmin || caller.role === "committee") {
        return jsonErr(
          "Forbidden: household members are read-only in Admin and Committee portals.",
          403,
        );
      }
      return jsonErr("Forbidden", 403);
    }

    case "update_member": {
      if (
        !caller.is_active ||
        !callerUser?.id ||
        (!isAdmin && caller.role !== "committee")
      ) {
        return jsonErr(
          "Forbidden: active Admin or Committee account required",
          403,
        );
      }

      for (const key of Object.keys(body)) {
        if (!ALLOWED_UPDATE_MEMBER_TOP_KEYS.has(key)) {
          return jsonErr(`Unsupported request field '${key}'`, 400);
        }
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!UUID_RE.test(houseId)) {
        return jsonErr("Valid 'house_id' UUID is required", 400);
      }

      const memberId =
        typeof body.member_id === "string" ? body.member_id.trim() : "";
      if (!UUID_RE.test(memberId)) {
        return jsonErr("Valid 'member_id' UUID is required", 400);
      }

      const parsedRowVersion = parseRequiredRowVersion(
        body.expected_row_version,
        "expected_row_version",
      );
      if (!parsedRowVersion.ok) {
        return jsonErr(parsedRowVersion.error, 400);
      }

      const sanitized = sanitizeStaffMemberUpdates(body.updates);
      if (!sanitized.ok) {
        return jsonErr(sanitized.error, 400);
      }

      const { data: updateResult, error: updateErr } = await adminClient.rpc(
        "staff_update_member_safely",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
          p_member_id: memberId,
          p_expected_row_version: parsedRowVersion.value,
          p_updates: sanitized.updates,
        },
      );

      if (updateErr) {
        return mapStaffMemberUpdateRpcError(updateErr);
      }

      if (!updateResult || typeof updateResult !== "object") {
        return jsonErr("Failed to update household member", 500);
      }

      const payload = updateResult as Record<string, unknown>;
      const updatedMemberObj = (payload.member ?? {}) as Record<string, unknown>;
      const updatedMemberHouse = (payload.household ?? {}) as Record<string, unknown>;
      const changedMemberFields = Object.keys(sanitized.updates);
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "member",
        action: "update_member",
        summary: "Updated household member",
        target_type: "member",
        target_id: memberId,
        target_label:
          typeof updatedMemberObj.full_name === "string"
            ? updatedMemberObj.full_name
            : typeof updatedMemberHouse.mahall_house_number === "string"
            ? updatedMemberHouse.mahall_house_number
            : null,
        metadata: {
          house_id: houseId,
          house_number:
            typeof updatedMemberHouse.mahall_house_number === "string"
              ? updatedMemberHouse.mahall_house_number
              : null,
          changed_fields: changedMemberFields,
          field_count: changedMemberFields.length,
        },
      });
      return jsonOk({
        success: true,
        member: payload.member ?? null,
        details: payload.details ?? null,
        household: payload.household ?? null,
        household_status: payload.household_status ?? null,
        previous_status: payload.previous_status ?? null,
        transitioned_to_pending: payload.transitioned_to_pending === true,
        completeness: payload.completeness ?? null,
      });
    }

    case "delete_member": {
      if (
        !caller.is_active ||
        !callerUser?.id ||
        (!isAdmin && caller.role !== "committee")
      ) {
        return jsonErr(
          "Forbidden: active Admin or Committee account required",
          403,
        );
      }

      for (const key of Object.keys(body)) {
        if (!ALLOWED_DELETE_MEMBER_TOP_KEYS.has(key)) {
          return jsonErr(`Unsupported request field '${key}'`, 400);
        }
      }

      const houseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";
      if (!UUID_RE.test(houseId)) {
        return jsonErr("Valid 'house_id' UUID is required", 400);
      }

      const memberId =
        typeof body.member_id === "string" ? body.member_id.trim() : "";
      if (!UUID_RE.test(memberId)) {
        return jsonErr("Valid 'member_id' UUID is required", 400);
      }

      let expectedRowVersion: number | null = null;
      if (
        body.expected_row_version !== undefined &&
        body.expected_row_version !== null
      ) {
        const parsedRowVersion = parseRequiredRowVersion(
          body.expected_row_version,
          "expected_row_version",
        );
        if (!parsedRowVersion.ok) {
          return jsonErr(parsedRowVersion.error, 400);
        }
        expectedRowVersion = parsedRowVersion.value;
      }

      const { data: deleteResult, error: deleteErr } = await adminClient.rpc(
        "staff_delete_member_safely",
        {
          p_staff_user_id: callerUser.id,
          p_house_id: houseId,
          p_member_id: memberId,
          p_expected_row_version: expectedRowVersion,
        },
      );

      if (deleteErr) {
        return mapStaffMemberDeleteRpcError(deleteErr, jsonErr);
      }

      if (!deleteResult || typeof deleteResult !== "object") {
        return jsonErr("Failed to delete household member", 500);
      }

      const payload = deleteResult as Record<string, unknown>;
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "member",
        action: "delete_member",
        summary: payload.deleted_was_head === true
          ? "Deleted Household Head member record"
          : "Deleted household member",
        target_type: "member",
        target_id:
          typeof payload.member_id === "string" ? payload.member_id : memberId,
        metadata: {
          house_id: houseId,
          deleted_was_head: payload.deleted_was_head === true,
          transitioned_to_pending: payload.transitioned_to_pending === true,
        },
      });
      return jsonOk({
        deleted: payload.deleted === true,
        deleted_was_head: payload.deleted_was_head === true,
        member_id: payload.member_id ?? memberId,
        details_row_version: payload.details_row_version ?? null,
        details: payload.details ?? null,
        household_status: payload.household_status ?? null,
        previous_status: payload.previous_status ?? null,
        is_approved: payload.is_approved === true,
        transitioned_to_pending: payload.transitioned_to_pending === true,
        completeness: payload.completeness ?? null,
      });
    }

    case "export_backup": {
      if (!callerUser?.id || !caller.is_active || !isAdmin) {
        return jsonErr(
          "Forbidden: only active admin accounts can export backup data",
          403,
        );
      }

      const operation =
        typeof body.operation === "string" ? body.operation.trim() : "";

      if (operation === "start") {
        const { data: snapshotMeta, error: snapErr } = await adminClient.rpc(
          "create_backup_export_snapshot",
          {
            p_requesting_user_id: callerUser.id,
            p_ttl_minutes: 30,
          },
        );
        if (snapErr) {
          console.error("export_backup start error:", snapErr.code ?? "rpc_error");
          const msg = snapErr.message ?? "";
          if (snapErr.code === "42501" || msg.includes("Forbidden")) {
            return jsonErr(
              "Forbidden: active admin membership required for backup export",
              403,
            );
          }
          return jsonErr("Failed to create consistent backup snapshot", 500);
        }
        if (
          typeof snapshotMeta !== "object" ||
          snapshotMeta === null ||
          Array.isArray(snapshotMeta)
        ) {
          return jsonErr("Invalid snapshot metadata returned by database", 500);
        }
        const meta = snapshotMeta as Record<string, unknown>;
        await recordCommitteeActivity(adminClient, caller, callerUser, {
          category: "export",
          action: "export_backup",
          summary: "Started full backup export snapshot",
          target_type: "backup_export_job",
          target_id: typeof meta.job_id === "string" ? meta.job_id : null,
        });
        return jsonOk({
          job_id: meta.job_id,
          snapshot_at: meta.snapshot_at,
          expires_at: meta.expires_at,
          expected_counts: meta.expected_counts,
          page_size: BACKUP_PAGE_SIZE,
          tables: BACKUP_TABLE_SCHEMA,
        });
      }

      if (
        operation !== "fetch_page" &&
        operation !== "complete" &&
        operation !== "abort"
      ) {
        return jsonErr(
          "Invalid 'operation'. Valid: start | fetch_page | complete | abort",
          400,
        );
      }

      const jobId = typeof body.job_id === "string" ? body.job_id.trim() : "";
      if (!UUID_RE.test(jobId)) {
        return jsonErr("Valid 'job_id' UUID is required", 400);
      }

      const { data: job, error: jobErr } = await adminClient
        .from("backup_export_jobs")
        .select(
          "id, requested_by_user_id, requested_by_role, status, snapshot_at, expires_at, expected_counts",
        )
        .eq("id", jobId)
        .maybeSingle<{
          id: string;
          requested_by_user_id: string;
          requested_by_role: string;
          status: string;
          snapshot_at: string;
          expires_at: string;
          expected_counts: Record<string, unknown>;
        }>();

      if (jobErr) {
        console.error("export_backup job lookup:", jobErr.code ?? "query_error");
        return jsonErr("Failed to load backup export job", 500);
      }
      if (!job) {
        return jsonErr("Backup export job not found or already cleaned up", 404);
      }
      if (job.requested_by_user_id !== callerUser.id) {
        return jsonErr("Forbidden: you do not own this backup export job", 403);
      }

      const nowIso = new Date().toISOString();

      if (operation === "abort") {
        const { error: abortErr } = await adminClient
          .from("backup_export_jobs")
          .delete()
          .eq("id", jobId)
          .eq("requested_by_user_id", callerUser.id);
        if (abortErr) {
          console.error("export_backup abort:", abortErr.code ?? "delete_error");
          return jsonErr("Failed to clean up aborted backup snapshot", 500);
        }
        await adminClient
          .from("backup_export_jobs")
          .delete()
          .lt("expires_at", nowIso);
        return jsonOk({
          aborted: true,
          snapshot_deleted: true,
          job_id: jobId,
        });
      }

      if (job.status !== "active") {
        return jsonErr("Backup export job is no longer active", 409);
      }

      const expiresAtMs = Date.parse(job.expires_at);
      if (!Number.isFinite(expiresAtMs) || expiresAtMs <= Date.now()) {
        await adminClient
          .from("backup_export_jobs")
          .delete()
          .eq("id", jobId)
          .eq("requested_by_user_id", callerUser.id);
        await adminClient
          .from("backup_export_jobs")
          .delete()
          .lt("expires_at", nowIso);
        return jsonErr(
          "Backup snapshot has expired. Please start a new export.",
          410,
        );
      }

      if (operation === "complete") {
        const { error: completeErr } = await adminClient
          .from("backup_export_jobs")
          .delete()
          .eq("id", jobId)
          .eq("requested_by_user_id", callerUser.id);
        if (completeErr) {
          console.error(
            "export_backup complete:",
            completeErr.code ?? "delete_error",
          );
          return jsonErr("Failed to finalize and clean up backup snapshot", 500);
        }
        await adminClient
          .from("backup_export_jobs")
          .delete()
          .lt("expires_at", nowIso);
        return jsonOk({
          completed: true,
          snapshot_deleted: true,
          job_id: jobId,
        });
      }

      // operation === "fetch_page"
      const rawTable = typeof body.table === "string" ? body.table.trim() : "";
      if (!isBackupTableName(rawTable)) {
        return jsonErr(
          "Invalid 'table'. Valid: houses | house_details | members | household_users | approvals",
          400,
        );
      }

      const rawAfterSeq = body.after_seq;
      const afterSeq = rawAfterSeq === undefined ? 0 : rawAfterSeq;
      if (
        typeof afterSeq !== "number" ||
        !Number.isInteger(afterSeq) ||
        afterSeq < 0
      ) {
        return jsonErr("'after_seq' must be a non-negative integer", 400);
      }

      const rawLimit = body.limit;
      const requestedLimit =
        rawLimit === undefined ? BACKUP_PAGE_SIZE : rawLimit;
      if (
        typeof requestedLimit !== "number" ||
        !Number.isInteger(requestedLimit) ||
        requestedLimit < 1
      ) {
        return jsonErr("'limit' must be a positive integer", 400);
      }
      const limit = Math.min(requestedLimit, BACKUP_PAGE_SIZE);

      const { data: snapshotRows, error: pageErr } = await adminClient
        .from("backup_export_snapshot_rows")
        .select("seq, row_id, row_data")
        .eq("job_id", jobId)
        .eq("table_name", rawTable)
        .gt("seq", afterSeq)
        .order("seq", { ascending: true })
        .limit(limit + 1);

      if (pageErr) {
        console.error(
          "export_backup fetch_page:",
          pageErr.code ?? "query_error",
        );
        return jsonErr("Failed to fetch snapshot page", 500);
      }

      const rawRows = snapshotRows ?? [];
      const hasMore = rawRows.length > limit;
      const pageRows = hasMore ? rawRows.slice(0, limit) : rawRows;
      const rows = pageRows.map((entry) => ({
        seq: entry.seq,
        row_id: entry.row_id,
        data: pickAllowlistedBackupRow(rawTable, entry.row_data),
      }));
      const nextAfterSeq =
        rows.length > 0 ? rows[rows.length - 1].seq : afterSeq;

      return jsonOk({
        job_id: jobId,
        table: rawTable,
        rows,
        has_more: hasMore,
        next_after_seq: nextAfterSeq,
      });
    }

    // LIST (active admin or committee member)
    case "list": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can list committee accounts",
          403,
        );
      }

      const search =
        typeof body.search === "string" ? body.search.trim() : "";
      const requestedLimit =
        typeof body.limit === "number" && Number.isInteger(body.limit)
          ? body.limit
          : 50;
      const limit = Math.min(Math.max(requestedLimit, 1), 100);
      const requestedOffset =
        typeof body.offset === "number" && Number.isInteger(body.offset)
          ? body.offset
          : 0;
      const offset = Math.max(requestedOffset, 0);

      let memberQuery = adminClient
        .from("committee_members")
        .select(
          "id, user_id, name, phone_number, role, is_active, created_at",
          { count: "exact" },
        )
        .eq("role", "committee")
        .order("created_at", { ascending: true })
        .range(offset, offset + limit - 1);
      if (search) {
        memberQuery = memberQuery.or(
          `name.ilike.%${search}%,phone_number.ilike.%${search}%`,
        );
      }
      const { data, error, count } = await memberQuery;

      if (error) {
        console.error("list:", error.message);
        return jsonErr("Failed to retrieve committee members", 500);
      }

      const members = data ?? [];
      const userIds = members.map((m: any) => m.user_id).filter(Boolean);
      let householdUserIds = new Set<string>();
      if (userIds.length > 0) {
        const { data: hhUsers, error: hhErr } = await adminClient
          .from("household_users")
          .select("user_id")
          .in("user_id", userIds);
        if (hhErr) {
          console.error("list household_users failed, code:", hhErr.code);
          return jsonErr("Failed to retrieve committee members", 500);
        }
        if (hhUsers) {
          householdUserIds = new Set(hhUsers.map((h: any) => h.user_id));
        }
      }
      const enrichedMembers = members.map((m: any) => ({
        ...m,
        has_household_account: householdUserIds.has(m.user_id),
      }));

      // Query unfinished cleanup jobs (without exposing raw auth_user_id to clients)
      const { data: pendingCleanups, error: pendingErr } = await adminClient
        .from("pending_auth_cleanups")
        .select(
          "id, committee_member_id, reason, status, attempts, last_attempt_at, created_at",
        )
        .in("reason", ["committee_removal", "claim_compensation"])
        .neq("status", "completed")
        .order("created_at", { ascending: false });

      if (pendingErr) {
        console.error("list pending_auth_cleanups failed, code:", pendingErr.code);
        return jsonErr("Failed to retrieve committee members", 500);
      }

      return jsonOk({
        members: enrichedMembers,
        total: count ?? 0,
        pending_cleanups: pendingCleanups ?? [],
      });
    }

    // CREATE (active admin or committee member)
    // Creates a committee account. If the phone already belongs to an existing
    // household user identity, their Auth identity is linked without creating a second
    // user or resetting their password.
    case "create": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can create committee accounts",
          403,
        );
      }
      if ("role" in body && body.role !== "committee") {
        return jsonErr(
          "Committee Accounts can only create Committee Member accounts",
          400,
        );
      }
      const name = typeof body.name === "string" ? body.name.trim() : "";
      const rawPhone =
        typeof body.phone_number === "string" ? body.phone_number.trim() : "";

      if (!name) return jsonErr("'name' is required", 400);
      if (!rawPhone) return jsonErr("'phone_number' is required", 400);

      const phone = normalisePhone(rawPhone);
      if (!phone || !/^[6-9][0-9]{9}$/.test(phone)) {
        return jsonErr(
          "Invalid phone number. Provide a valid 10-digit Indian mobile number.",
          400,
        );
      }

      // Duplicate-phone check in committee_members
      const { data: existing, error: duplicateCheckErr } = await adminClient
        .from("committee_members")
        .select("id")
        .eq("phone_number", phone)
        .maybeSingle();

      if (duplicateCheckErr) {
        console.error("create duplicate check:", duplicateCheckErr.message);
        return jsonErr(
          "Could not verify whether this phone number is available",
          500,
        );
      }
      if (existing) {
        return jsonErr(
          "A committee member with this phone number already exists.",
          409,
        );
      }

      // Check whether this phone identity already exists
      const { data: existingIdentity, error: identityErr } = await adminClient
        .from("user_phone_identities")
        .select("user_id, phone_number")
        .eq("phone_number", phone)
        .maybeSingle();

      if (identityErr) {
        console.error("create phone identity check:", identityErr.message);
        return jsonErr("Failed to verify user identity", 500);
      }

      // Path A: Existing Identity (e.g. Household resident being appointed to Committee)
      if (existingIdentity) {
        if (existingIdentity.phone_number !== phone || !existingIdentity.user_id) {
          return jsonErr("Identity record data is inconsistent.", 500);
        }

        const { data: newMember, error: linkErr } = await adminClient.rpc(
          "link_existing_user_as_committee_member",
          {
            p_phone_number: phone,
            p_name: name,
          },
        );

        if (linkErr || !newMember) {
          console.error(
            "link_existing_user_as_committee_member failed:",
            linkErr?.code,
            linkErr?.message,
          );
          if (linkErr?.code === "P0001") {
            return jsonErr(linkErr.message, 400);
          }
          if (linkErr?.code === "P0002") {
            return jsonErr(
              "This household account is no longer active or its phone identity was removed. Please try again.",
              409,
            );
          }
          if (linkErr?.code === "P0003") {
            return jsonErr(
              "An existing user identity exists for this phone number, but no associated household relationship was found.",
              400,
            );
          }
          if (linkErr?.code === "23505") {
            return jsonErr(
              linkErr.message ||
                "A committee member with this phone number or identity already exists.",
              409,
            );
          }
          return jsonErr("Failed to link committee member record", 500);
        }

        await recordCommitteeActivity(adminClient, caller, callerUser, {
          category: "account",
          action: "create",
          summary: "Granted committee access to existing resident account",
          target_type: "committee_member",
          target_id:
            typeof (newMember as Record<string, unknown>).id === "string"
              ? ((newMember as Record<string, unknown>).id as string)
              : null,
          target_label: name,
          metadata: {
            is_existing_account: true,
          },
        });

        return jsonOk(
          {
            member: newMember,
            is_existing_account: true,
            message:
              "Committee access granted to existing resident account. The member must continue using their existing mobile number and password.",
          },
          201,
        );
      }

      // Path B: Brand new committee account creation
      const tempPassword = generateTemporaryPassword();

      // Canonical identity across all modules
      const canonicalEmail = `${phone}@accounts.ramapuram-mahall.local`;

      const { data: authData, error: authErr } =
        await adminClient.auth.admin.createUser({
          email: canonicalEmail,
          password: tempPassword,
          email_confirm: true,
          user_metadata: { name, phone_number: phone, role: "committee" },
        });

      if (authErr || !authData.user) {
        console.error("auth create:", authErr?.message);
        if (
          authErr?.message?.toLowerCase().includes("already registered") ||
          authErr?.code === "email_exists"
        ) {
          return jsonErr("An account with this phone number already exists.", 409);
        }
        return jsonErr("Failed to create authentication account", 500);
      }

      const newUserId = authData.user.id;

      // Safe creation sequence:
      // Insert user_phone_identities FIRST (before committee_members).
      // user_phone_identities has: references auth.users (id) on delete cascade.
      // If identity insertion fails, deleting the Auth user cleanly succeeds without FK RESTRICT blocks.
      const { error: phoneIdentErr } = await adminClient
        .from("user_phone_identities")
        .insert({
          user_id: newUserId,
          phone_number: phone,
        });

      if (phoneIdentErr) {
        console.error(
          "db insert user_phone_identities failed, code:",
          phoneIdentErr.code,
        );
        let cleanupFailed = false;
        try {
          const { error: deleteUserErr } = await adminClient.auth.admin.deleteUser(newUserId);
          if (deleteUserErr) {
            console.error("compensation deleteUser failed, code:", deleteUserErr.status);
            cleanupFailed = true;
          }
        } catch (cleanupEx) {
          console.error(
            "compensation deleteUser threw error:",
            cleanupEx instanceof Error ? cleanupEx.name : "UnknownError",
          );
          cleanupFailed = true;
        }

        if (cleanupFailed) {
          return jsonErr(
            "Failed to establish global phone identity; account cleanup could not be completed.",
            500,
          );
        }
        if (phoneIdentErr.code === "23505") {
          return jsonErr("An account with this phone number already exists.", 409);
        }
        return jsonErr("Failed to establish global phone identity", 500);
      }

      // Insert committee_members SECOND (after identity mapping is confirmed).
      const { data: newMember, error: insertErr } = await adminClient
        .from("committee_members")
        .insert({
          name,
          phone_number: phone,
          role: "committee",
          is_active: true,
          user_id: newUserId,
        })
        .select("id, name, phone_number, role, is_active, created_at")
        .single();

      if (insertErr || !newMember) {
        console.error(
          "db insert committee_members failed, code:",
          insertErr?.code,
        );
        let cleanupFailed = false;
        try {
          // Deleting auth user cascades to user_phone_identities (on delete cascade).
          // Since committee_members insert failed, no RESTRICT FK exists on auth.users.
          const { error: deleteUserErr } = await adminClient.auth.admin.deleteUser(newUserId);
          if (deleteUserErr) {
            console.error(
              "compensation deleteUser after cm insert failure failed, code:",
              deleteUserErr.status,
            );
            cleanupFailed = true;
          }
        } catch (cleanupEx) {
          console.error(
            "compensation deleteUser after cm insert failure threw error:",
            cleanupEx instanceof Error ? cleanupEx.name : "UnknownError",
          );
          cleanupFailed = true;
        }

        if (cleanupFailed) {
          return jsonErr(
            "Failed to create committee member record; account cleanup could not be completed.",
            500,
          );
        }
        if (insertErr?.code === "23505") {
          return jsonErr(
            "A committee member with this phone number already exists.",
            409,
          );
        }
        return jsonErr("Failed to create committee member record", 500);
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "create",
        summary: "Created new committee member account",
        target_type: "committee_member",
        target_id:
          typeof (newMember as Record<string, unknown>).id === "string"
            ? ((newMember as Record<string, unknown>).id as string)
            : null,
        target_label: name,
        metadata: {
          is_existing_account: false,
        },
      });

      // Temporary password returned ONCE -- not stored, not logged
      return jsonOk(
        {
          member: newMember,
          temporary_password: tempPassword,
          is_existing_account: false,
          note: "Share this password securely. It will not be shown again.",
        },
        201,
      );
    }

    // UPDATE (name / phone) (active admin or committee member)
    // Both Admins and Committee members can update committee member records.
    // Admin accounts cannot be managed here.
    case "update": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can update committee accounts",
          403,
        );
      }
      const targetId =
        typeof body.target_id === "string" ? body.target_id.trim() : "";
      if (!targetId) return jsonErr("'target_id' is required", 400);

      const requestedName =
        typeof body.name === "string" && body.name.trim()
          ? body.name.trim()
          : null;
      const rawPhone =
        typeof body.phone_number === "string" ? body.phone_number.trim() : "";
      let requestedPhone: string | null = null;
      if (rawPhone) {
        requestedPhone = normalisePhone(rawPhone);
        if (!requestedPhone || !/^[6-9][0-9]{9}$/.test(requestedPhone)) {
          return jsonErr(
            "Invalid phone_number format. Provide a valid 10-digit Indian mobile number.",
            400,
          );
        }
      }
      if (requestedName === null && requestedPhone === null) {
        return jsonErr("No updatable fields provided", 400);
      }

      const { data: target, error: fetchErr } = await adminClient
        .from("committee_members")
        .select("id, user_id, name, phone_number, role, is_active, created_at")
        .eq("id", targetId)
        .maybeSingle<CMRow>();

      if (fetchErr) {
        console.error("update fetch:", fetchErr.message);
        return jsonErr("Server error", 500);
      }
      if (!target) return jsonErr("Target member not found", 404);
      if (target.role === "admin") {
        return jsonErr(
          "Admin accounts cannot be managed through Committee Accounts",
          403,
        );
      }

      const { data: pendingOperation, error: pendingErr } = await adminClient
        .from(PHONE_SYNC_TABLE)
        .select("*")
        .eq("member_id", target.id)
        .maybeSingle<PhoneSyncOperation>();
      if (pendingErr) {
        console.error("phone sync pending lookup:", pendingErr.message);
        return jsonErr("Could not check for a pending phone update", 500);
      }
      if (pendingOperation) {
        const isPendingPhoneRequested =
          requestedPhone !== null && requestedPhone !== target.phone_number;
        const pendingCredentialGuard =
          await checkTargetHouseholdCredentialRestriction(
            target.user_id,
            isPendingPhoneRequested
              ? "Forbidden: login mobile numbers for accounts linked to a household cannot be changed by another staff member."
              : "A pending phone update cannot be completed because this account is linked to a household.",
            isPendingPhoneRequested ? 403 : 409,
          );
        if (pendingCredentialGuard) return pendingCredentialGuard;

        const recovered = await finishPhoneOperation(pendingOperation, target);
        if ("response" in recovered) return recovered.response;
        const isRetry = isPhoneUpdateRetryMatch(
          pendingOperation,
          requestedPhone,
          requestedName,
          recovered.member.name,
        );
        if (recovered.nameConflict) {
          return jsonErr(
            "The phone was synchronized, but the requested name was not applied because it changed concurrently.",
            409,
          );
        }
        if (isRetry) return jsonOk({ member: recovered.member });
        return jsonErr(
          "A previous phone update was recovered. Retry this request to apply the new changes.",
          409,
        );
      }

      const isPhoneChangeRequested =
        requestedPhone !== null && requestedPhone !== target.phone_number;

      if (!isPhoneChangeRequested) {
        if (requestedName === null || requestedName === target.name) {
          return jsonOk({ member: target });
        }
        const { data: updated, error: updateErr } = await adminClient
          .from("committee_members")
          .update({ name: requestedName })
          .eq("id", targetId)
          .select("id, name, phone_number, role, is_active, created_at")
          .single();
        if (updateErr) {
          console.error("update name:", updateErr.message);
          return jsonErr("Failed to update member", 500);
        }
        await recordCommitteeActivity(adminClient, caller, callerUser, {
          category: "account",
          action: "update",
          summary: "Updated committee member name",
          target_type: "committee_member",
          target_id: targetId,
          target_label: requestedName,
          metadata: {
            changed_fields: ["name"],
          },
        });
        return jsonOk({ member: updated });
      }

      const phoneCredentialGuard =
        await checkTargetHouseholdCredentialRestriction(
          target.user_id,
          "Forbidden: login mobile numbers for accounts linked to a household cannot be changed by another staff member.",
          403,
        );
      if (phoneCredentialGuard) return phoneCredentialGuard;

      const { data: duplicate, error: duplicateErr } = await adminClient
        .from("committee_members")
        .select("id")
        .eq("phone_number", requestedPhone)
        .neq("id", targetId)
        .maybeSingle();
      if (duplicateErr) {
        console.error("update phone duplicate check:", duplicateErr.message);
        return jsonErr("Could not validate phone number uniqueness", 500);
      }
      if (duplicate) {
        return jsonErr("Another member already uses this phone number", 409);
      }

      const { data: duplicateIdentity, error: duplicateIdentErr } = await adminClient
        .from("user_phone_identities")
        .select("user_id")
        .eq("phone_number", requestedPhone)
        .neq("user_id", target.user_id)
        .maybeSingle();
      if (duplicateIdentErr) {
        console.error("update phone identity check:", duplicateIdentErr.message);
        return jsonErr("Could not validate phone number uniqueness", 500);
      }
      if (duplicateIdentity) {
        return jsonErr("Another user account is already registered with this phone number", 409);
      }

      const { data: duplicateHouse, error: duplicateHouseErr } = await adminClient
        .from("houses")
        .select("id")
        .eq("phone_number", requestedPhone)
        .maybeSingle();
      if (duplicateHouseErr) {
        console.error("update house phone check:", duplicateHouseErr.message);
        return jsonErr("Could not validate phone number uniqueness", 500);
      }
      if (duplicateHouse) {
        const { data: mapping } = await adminClient
          .from("household_users")
          .select("house_id")
          .eq("user_id", target.user_id)
          .eq("house_id", duplicateHouse.id)
          .maybeSingle();
        if (!mapping) {
          return jsonErr("Another household is already registered with this phone number", 409);
        }
      }

      const { data: createdOperation, error: createOperationErr } =
        await adminClient
          .from(PHONE_SYNC_TABLE)
          .insert({
            member_id: target.id,
            user_id: target.user_id,
            expected_phone: target.phone_number,
            desired_phone: requestedPhone,
            expected_name: target.name,
            desired_name: requestedName,
            name_requested: requestedName !== null,
          })
          .select("*")
          .single<PhoneSyncOperation>();
      if (createOperationErr || !createdOperation) {
        console.error(
          "phone sync operation create:",
          createOperationErr?.message ?? "No operation returned",
        );
        return jsonErr(
          "Another phone update is already in progress. Retry after it completes.",
          409,
        );
      }

      const completed = await finishPhoneOperation(createdOperation, target);
      if ("response" in completed) return completed.response;
      if (completed.nameConflict) {
        return jsonErr(
          "The phone was synchronized, but the requested name was not applied because it changed concurrently.",
          409,
        );
      }
      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "update",
        summary: "Updated committee member account",
        target_type: "committee_member",
        target_id: targetId,
        target_label: completed.member.name,
        metadata: {
          changed_fields: [
            "phone_number",
            ...(requestedName !== null && requestedName !== target.name
              ? ["name"]
              : []),
          ],
        },
      });
      return jsonOk({ member: completed.member });
    }

    // REMOVE (active admin or committee member)
    case "remove": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only admins and committee members can remove accounts",
          403,
        );
      }
      const targetId =
        typeof body.target_id === "string" ? body.target_id.trim() : "";
      if (!targetId) return jsonErr("'target_id' is required", 400);
      if (targetId === caller.id) {
        return jsonErr("You cannot remove your own account", 400);
      }

      const { data: target, error: fetchErr } = await adminClient
        .from("committee_members")
        .select("id, user_id, name, phone_number, role, is_active")
        .eq("id", targetId)
        .maybeSingle<CMRow>();

      if (fetchErr) {
        console.error("remove fetch:", fetchErr.message);
        return jsonErr("Server error", 500);
      }
      if (!target) return jsonErr("Target member not found", 404);
      if (target.role === "admin") {
        return jsonErr(
          "Admin accounts cannot be managed through Committee Accounts",
          403,
        );
      }

      // Check and recover any pending phone synchronization operation
      const { data: pendingOperation, error: pendingErr } = await adminClient
        .from(PHONE_SYNC_TABLE)
        .select("*")
        .eq("member_id", target.id)
        .maybeSingle<PhoneSyncOperation>();
      if (pendingErr) {
        console.error("phone sync pending lookup:", pendingErr.message);
        return jsonErr("Could not check for a pending phone update", 500);
      }
      if (pendingOperation) {
        const pendingRemoveGuard =
          await checkTargetHouseholdCredentialRestriction(
            target.user_id,
            "Cannot remove member while a conflicting pending phone update exists on a household-linked account.",
            409,
          );
        if (pendingRemoveGuard) return pendingRemoveGuard;

        const recovered = await finishPhoneOperation(pendingOperation, target);
        if ("response" in recovered) {
          return recovered.response;
        }
        // Verify no pending operation remains
        const { data: checkOp, error: checkOpErr } = await adminClient
          .from(PHONE_SYNC_TABLE)
          .select("operation_id")
          .eq("member_id", target.id)
          .maybeSingle();
        if (checkOpErr || checkOp) {
          return jsonErr(
            "Cannot remove member while a phone update is pending resolution. Please retry.",
            409,
          );
        }
      }

      // Call safe atomic removal RPC
      const { data: removeData, error: removeErr } = await adminClient.rpc(
        "remove_committee_member_safely",
        {
          p_caller_id: caller.id,
          p_target_id: targetId,
        },
      );

      if (removeErr) {
        console.error("remove_committee_member_safely, code:", removeErr.code);
        if (removeErr.code === "P0001") {
          return jsonErr("Missing required caller or target identifier", 400);
        }
        if (removeErr.code === "P0002") {
          return jsonErr("Caller committee account not found", 403);
        }
        if (removeErr.code === "42501") {
          return jsonErr(
            "Forbidden: caller is not authorized to remove committee accounts",
            403,
          );
        }
        if (removeErr.code === "P0003") {
          return jsonErr(
            "Self-removal is not permitted. Another administrator or committee member must remove this account.",
            400,
          );
        }
        if (removeErr.code === "P0004") {
          return jsonErr("Target member not found", 404);
        }
        if (removeErr.code === "P0005") {
          return jsonErr("Admin accounts cannot be removed", 403);
        }
        if (removeErr.code === "P0006") {
          return jsonErr(
            "Cannot remove committee member with pending phone synchronization operation",
            409,
          );
        }
        return jsonErr("Failed to remove committee member", 500);
      }

      const removeResult = removeData as {
        target_id: string;
        target_user_id: string;
        has_household_account: boolean;
        should_delete_auth_user: boolean;
        affected_approvals: number;
      };

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "remove",
        summary: "Removed committee member account",
        target_type: "committee_member",
        target_id: targetId,
        target_label: target.name,
        metadata: {
          has_household_account: removeResult.has_household_account === true,
        },
      });

      // Cancel any remaining active staff password reset requests for the removed user
      const removeCancelIso = new Date().toISOString();
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_by: callerUser.id,
          cancelled_at: removeCancelIso,
          updated_at: removeCancelIso,
        })
        .eq("user_id", removeResult.target_user_id)
        .in("status", ["pending", "code_issued"]);

      // For shared household accounts, Auth user must be preserved
      if (!removeResult.should_delete_auth_user) {
        let authBanStatus: "banned" | "unbanned" | "unknown" = "unknown";
        let bannedUntil: string | null = null;

        const { data: userData, error: userErr } =
          await adminClient.auth.admin.getUserById(removeResult.target_user_id);
        if (!userErr && userData?.user) {
          bannedUntil = userData.user.banned_until ?? null;
          if (bannedUntil && new Date(bannedUntil).getTime() > Date.now()) {
            authBanStatus = "banned";
          } else {
            authBanStatus = "unbanned";
          }
        } else if (userErr) {
          console.error(
            "getUserById ban check failed, status:",
            userErr.status ?? "unknown",
          );
        }

        return jsonOk({
          message: "Committee access removed. Household account preserved.",
          has_household_account: true,
          auth_ban_status: authBanStatus,
          banned_until: bannedUntil,
          target_id: targetId,
          affected_approvals: removeResult.affected_approvals,
        });
      }

      // For committee-only accounts, atomically claim lease and process Auth deletion
      const { data: claimData, error: claimErr } = await adminClient.rpc(
        "claim_committee_auth_cleanup",
        {
          p_committee_member_id: targetId,
          p_lease_seconds: 60,
        },
      );

      if (claimErr) {
        console.error("claim_committee_auth_cleanup error, code:", claimErr.code);
        return jsonErr(
          "Committee account removed, but Auth cleanup could not be initiated. Please retry cleanup.",
          502,
        );
      }

      return await processClaimedAuthCleanup(
        targetId,
        claimData as {
          claimed: boolean;
          already_completed: boolean;
          job_id?: string;
          auth_user_id?: string;
          attempts?: number;
          message?: string;
        },
      );
    }

    // RETRY_AUTH_CLEANUP (active admin or committee member)
    case "retry_auth_cleanup": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only admins and committee members can retry Auth cleanup",
          403,
        );
      }

      const committeeMemberId =
        typeof body.committee_member_id === "string"
          ? body.committee_member_id.trim()
          : "";
      const cleanupJobId =
        typeof body.cleanup_job_id === "string"
          ? body.cleanup_job_id.trim()
          : "";

      if (committeeMemberId && cleanupJobId) {
        return jsonErr(
          "Provide either 'committee_member_id' or 'cleanup_job_id', not both.",
          400,
        );
      }

      if (!committeeMemberId && !cleanupJobId) {
        return jsonErr(
          "'committee_member_id' or 'cleanup_job_id' is required",
          400,
        );
      }

      if (cleanupJobId) {
        if (!UUID_RE.test(cleanupJobId)) {
          return jsonErr("'cleanup_job_id' must be a valid UUID", 400);
        }

        const { data: claimData, error: claimErr } = await adminClient.rpc(
          "claim_registration_auth_cleanup",
          {
            p_cleanup_job_id: cleanupJobId,
            p_lease_seconds: 60,
          },
        );

        if (claimErr) {
          console.error(
            "claim_registration_auth_cleanup error, code:",
            claimErr.code,
          );
          return jsonErr("Failed to claim registration Auth cleanup job", 500);
        }

        return await processClaimedRegistrationCleanup(
          cleanupJobId,
          claimData as {
            claimed: boolean;
            already_completed: boolean;
            not_found?: boolean;
            protected?: boolean;
            has_household_account?: boolean;
            job_id?: string;
            house_id?: string | null;
            auth_user_id?: string;
            attempts?: number;
            message?: string;
          },
        );
      }

      if (!UUID_RE.test(committeeMemberId)) {
        return jsonErr("'committee_member_id' must be a valid UUID", 400);
      }

      const { data: claimData, error: claimErr } = await adminClient.rpc(
        "claim_committee_auth_cleanup",
        {
          p_committee_member_id: committeeMemberId,
          p_lease_seconds: 60,
        },
      );

      if (claimErr) {
        console.error("claim_committee_auth_cleanup error, code:", claimErr.code);
        return jsonErr("Failed to claim Auth cleanup job", 500);
      }

      return await processClaimedAuthCleanup(
        committeeMemberId,
        claimData as {
          claimed: boolean;
          already_completed: boolean;
          job_id?: string;
          auth_user_id?: string;
          attempts?: number;
          message?: string;
        },
      );
    }


    // RESET_PASSWORD (active admin or committee member)
    // Issues a new temporary password. Never reveals the existing password.
    // Blocked for inactive accounts, admin accounts, and accounts linked to a household.
    // Callers cannot reset their own password (must use change_own_password).
    // This action does not explicitly revoke sessions or guarantee immediate
    // invalidation of issued access JWTs.
    case "reset_password": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can reset another member's password",
          403,
        );
      }
      const targetId =
        typeof body.target_id === "string" ? body.target_id.trim() : "";
      if (!targetId) return jsonErr("'target_id' is required", 400);
      if (targetId === caller.id) {
        return jsonErr(
          "Use 'change_own_password' to update your own password",
          400,
        );
      }

      const { data: target, error: fetchErr } = await adminClient
        .from("committee_members")
        .select("id, user_id, role, is_active")
        .eq("id", targetId)
        .maybeSingle<CMRow>();

      if (fetchErr) {
        console.error("reset_password fetch:", fetchErr.message);
        return jsonErr("Server error", 500);
      }
      if (!target) return jsonErr("Target member not found", 404);
      if (target.user_id === callerUser.id) {
        return jsonErr(
          "Use 'change_own_password' to update your own password",
          400,
        );
      }
      if (target.role === "admin") {
        return jsonErr(
          "Admin accounts cannot be managed through Committee Accounts",
          403,
        );
      }
      if (!target.is_active) {
        return jsonErr(
          "Cannot reset password for an inactive account.",
          400,
        );
      }

      const passwordCredentialGuard =
        await checkTargetHouseholdCredentialRestriction(
          target.user_id,
          "Forbidden: passwords for accounts linked to a household cannot be reset by another staff member.",
          403,
        );
      if (passwordCredentialGuard) return passwordCredentialGuard;

      const tempPassword = generateTemporaryPassword();

      const { error: pwErr } = await adminClient.auth.admin.updateUserById(
        target.user_id,
        { password: tempPassword },
      );
      if (pwErr) {
        console.error("reset_password:", pwErr.message);
        return jsonErr("Failed to reset password", 500);
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "reset_password",
        summary: "Reset committee member password",
        target_type: "committee_member",
        target_id: targetId,
      });

      // Returned once -- never stored, never logged
      return jsonOk({
        temporary_password: tempPassword,
        note: "Share this password securely. It will not be shown again.",
      });
    }

    // CHANGE_OWN_PASSWORD (any active staff member)
    // Requires the caller's current password to prevent session-hijack abuse.
    // The current password is verified via signInWithPassword and never logged.
    case "change_own_password": {
      const currentPassword =
        typeof body.current_password === "string" ? body.current_password : "";
      const newPassword =
        typeof body.new_password === "string" ? body.new_password : "";

      if (!currentPassword) {
        return jsonErr("'current_password' is required", 400);
      }
      if (!newPassword || newPassword.length < 8) {
        return jsonErr("'new_password' must be at least 8 characters", 400);
      }
      if (currentPassword === newPassword) {
        return jsonErr(
          "New password must be different from the current password",
          400,
        );
      }

      const callerEmail =
        typeof callerUser.email === "string" ? callerUser.email.trim() : "";
      if (!callerEmail) {
        return jsonErr(
          "Cannot verify the current password for this authenticated account",
          401,
        );
      }

      // Keep password verification isolated from the privileged client's Auth state.
      const passwordVerifier = createClient(supabaseUrl, serviceRoleKey, {
        auth: {
          autoRefreshToken: false,
          persistSession: false,
          detectSessionInUrl: false,
        },
      });
      const { error: verifyErr } =
        await passwordVerifier.auth.signInWithPassword({
          email: callerEmail,
          password: currentPassword,
        });
      if (verifyErr) {
        // Do not expose the underlying error detail to the caller.
        return jsonErr("Current password is incorrect", 401);
      }

      const { error: verifierSignOutErr } =
        await passwordVerifier.auth.signOut({ scope: "local" });
      if (verifierSignOutErr) {
        console.error(
          "change_own_password verification session cleanup:",
          verifierSignOutErr.message,
        );
        return jsonErr(
          "Could not safely complete current-password verification",
          500,
        );
      }

      const { error: pwErr } = await adminClient.auth.admin.updateUserById(
        callerUser.id,
        { password: newPassword },
      );
      if (pwErr) {
        console.error("change_own_password:", pwErr.message);
        return jsonErr("Failed to update password", 500);
      }
      return jsonOk({ message: "Password updated successfully" });
    }

    case "list_password_reset_requests": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can view password reset requests",
          403,
        );
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const sevenDaysAgoIso = new Date(
        nowMs - 7 * 24 * 60 * 60 * 1000,
      ).toISOString();

      // Auto-expire any past-due issued codes before listing
      const { error: expireErr } = await adminClient
        .from("password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("status", "code_issued")
        .lte("code_expires_at", nowIso);

      if (expireErr) {
        console.error(
          "list_password_reset_requests expire stale:",
          expireErr.code,
        );
      }

      const selectCols =
        "id, user_id, house_id, status, code_expires_at, code_attempts, issued_by, issued_at, completed_at, cancelled_by, cancelled_at, requested_at, updated_at";

      const [
        { data: activeRows, error: activeErr },
        { data: recentRows, error: recentErr },
      ] = await Promise.all([
        adminClient
          .from("password_reset_requests")
          .select(selectCols)
          .in("status", ["pending", "code_issued"])
          .order("requested_at", { ascending: false })
          .limit(200),
        adminClient
          .from("password_reset_requests")
          .select(selectCols)
          .in("status", ["completed", "cancelled", "expired"])
          .gte("requested_at", sevenDaysAgoIso)
          .order("requested_at", { ascending: false })
          .limit(100),
      ]);

      if (activeErr || recentErr) {
        console.error(
          "list_password_reset_requests query:",
          activeErr?.code ?? recentErr?.code,
        );
        return jsonErr("Failed to fetch password reset requests", 500);
      }

      const combinedRows = [...(activeRows ?? []), ...(recentRows ?? [])];
      if (combinedRows.length === 0) {
        return jsonOk({ requests: [] });
      }

      const houseIds = Array.from(
        new Set(
          combinedRows
            .map((r) => String(r.house_id ?? ""))
            .filter((v) => v.length > 0),
        ),
      );
      const userIds = Array.from(
        new Set(
          combinedRows
            .map((r) => String(r.user_id ?? ""))
            .filter((v) => v.length > 0),
        ),
      );

      const [
        { data: housesData, error: housesErr },
        { data: detailsData, error: detailsErr },
        { data: phonesData, error: phonesErr },
      ] = await Promise.all([
        adminClient
          .from("houses")
          .select("id, mahall_house_number, phone_number, status")
          .in("id", houseIds),
        adminClient
          .from("house_details")
          .select("house_id, head_name, house_name, phone_number")
          .in("house_id", houseIds),
        adminClient
          .from("user_phone_identities")
          .select("user_id, phone_number")
          .in("user_id", userIds),
      ]);

      if (housesErr || detailsErr || phonesErr) {
        console.error(
          "list_password_reset_requests enrich:",
          housesErr?.code ?? detailsErr?.code ?? phonesErr?.code,
        );
        return jsonErr("Failed to load household reset details", 500);
      }

      const houseMap = new Map<string, Record<string, unknown>>();
      for (const h of housesData ?? []) {
        houseMap.set(String(h.id), h as Record<string, unknown>);
      }
      const detailsMap = new Map<string, Record<string, unknown>>();
      for (const d of detailsData ?? []) {
        detailsMap.set(String(d.house_id), d as Record<string, unknown>);
      }
      const phoneMap = new Map<string, string>();
      for (const p of phonesData ?? []) {
        if (typeof p.phone_number === "string") {
          phoneMap.set(String(p.user_id), p.phone_number);
        }
      }

      const requests = combinedRows.map((row) => {
        const house = houseMap.get(String(row.house_id));
        const details = detailsMap.get(String(row.house_id));
        const phone =
          phoneMap.get(String(row.user_id)) ??
          (typeof house?.phone_number === "string"
            ? house.phone_number
            : null) ??
          (typeof details?.phone_number === "string"
            ? details.phone_number
            : null);

        return {
          id: row.id,
          house_id: row.house_id,
          house_number: house?.mahall_house_number ?? null,
          head_name: details?.head_name ?? null,
          house_name: details?.house_name ?? null,
          phone,
          status: row.status,
          requested_at: row.requested_at,
          code_expires_at: row.code_expires_at ?? null,
          issued_at: row.issued_at ?? null,
          completed_at: row.completed_at ?? null,
          cancelled_at: row.cancelled_at ?? null,
          code_attempts: row.code_attempts ?? 0,
        };
      });

      return jsonOk({ requests });
    }

    case "issue_password_reset_code": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can issue password reset codes",
          403,
        );
      }

      const rawRequestId =
        typeof body.request_id === "string" ? body.request_id.trim() : "";
      const rawHouseId =
        typeof body.house_id === "string" ? body.house_id.trim() : "";

      if (!rawRequestId && !rawHouseId) {
        return jsonErr("'request_id' or 'house_id' is required", 400);
      }
      if (rawRequestId && !UUID_RE.test(rawRequestId)) {
        return jsonErr("'request_id' must be a valid UUID", 400);
      }
      if (rawHouseId && !UUID_RE.test(rawHouseId)) {
        return jsonErr("'house_id' must be a valid UUID", 400);
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const expiresAt = new Date(nowMs + 30 * 60 * 1000).toISOString();

      type ResetReqRow = {
        id: string;
        user_id: string;
        house_id: string;
        status: string;
        code_expires_at: string | null;
      };
      let targetHouseId = rawHouseId;
      let existingRequest: ResetReqRow | null = null;

      if (rawRequestId) {
        const { data: reqRow, error: reqFetchErr } = await adminClient
          .from("password_reset_requests")
          .select("id, user_id, house_id, status, code_expires_at")
          .eq("id", rawRequestId)
          .maybeSingle();

        if (reqFetchErr) {
          console.error(
            "issue_password_reset_code fetch request:",
            reqFetchErr.code,
          );
          return jsonErr("Failed to load password reset request", 500);
        }
        if (!reqRow) {
          return jsonErr("Password reset request not found", 404);
        }
        if (targetHouseId && targetHouseId !== reqRow.house_id) {
          return jsonErr(
            "'house_id' does not match the specified reset request",
            400,
          );
        }
        targetHouseId = String(reqRow.house_id);
        existingRequest = reqRow as ResetReqRow;
      }

      const [
        { data: house, error: houseErr },
        { data: hhUser, error: hhUserErr },
        { data: details, error: detailsErr },
      ] = await Promise.all([
        adminClient
          .from("houses")
          .select("id, mahall_house_number, phone_number, status")
          .eq("id", targetHouseId)
          .maybeSingle(),
        adminClient
          .from("household_users")
          .select("user_id, house_id")
          .eq("house_id", targetHouseId)
          .maybeSingle(),
        adminClient
          .from("house_details")
          .select("head_name, phone_number")
          .eq("house_id", targetHouseId)
          .limit(1)
          .maybeSingle(),
      ]);

      if (houseErr || hhUserErr || detailsErr) {
        console.error(
          "issue_password_reset_code house lookup:",
          houseErr?.code ?? hhUserErr?.code ?? detailsErr?.code,
        );
        return jsonErr("Failed to verify household account", 500);
      }
      if (!house) {
        return jsonErr("Household not found", 404);
      }
      if (!["draft", "pending", "approved"].includes(String(house.status ?? ""))) {
        return jsonErr(
          "Password reset codes can only be issued for claimed active households",
          409,
        );
      }
      if (!hhUser || typeof hhUser.user_id !== "string") {
        return jsonErr(
          "This household does not have a registered login account yet",
          409,
        );
      }

      // Role-ceiling guard: prevent issuing resident reset codes for active committee or admin accounts
      const { data: staffMembership, error: staffCheckErr } = await adminClient
        .from("committee_members")
        .select("id, role, is_active")
        .eq("user_id", hhUser.user_id)
        .maybeSingle();

      if (staffCheckErr) {
        console.error(
          "issue_password_reset_code staff role check:",
          staffCheckErr.code,
        );
        return jsonErr("Failed to verify household account permissions", 500);
      }
      if (
        staffMembership &&
        staffMembership.is_active === true &&
        (staffMembership.role === "committee" ||
          staffMembership.role === "admin")
      ) {
        return jsonErr(
          "Forbidden: household reset codes cannot be issued for active committee or admin accounts.",
          403,
        );
      }

      // Expire any past-due issued code on this house cleanly
      await adminClient
        .from("password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("house_id", targetHouseId)
        .eq("status", "code_issued")
        .lte("code_expires_at", nowIso);

      if (existingRequest) {
        const isExpiredAlready =
          existingRequest.status === "code_issued" &&
          existingRequest.code_expires_at !== null &&
          Date.parse(existingRequest.code_expires_at) <= nowMs;
        if (
          isExpiredAlready ||
          !["pending", "code_issued"].includes(existingRequest.status)
        ) {
          return jsonErr(
            "This password reset request is already closed. Issue a new code directly if needed.",
            409,
          );
        }
      } else {
        const { data: activeForHouse, error: activeForHouseErr } =
          await adminClient
            .from("password_reset_requests")
            .select("id, user_id, house_id, status, code_expires_at")
            .eq("house_id", targetHouseId)
            .in("status", ["pending", "code_issued"])
            .maybeSingle();

        if (activeForHouseErr) {
          console.error(
            "issue_password_reset_code active lookup:",
            activeForHouseErr.code,
          );
          return jsonErr("Failed to check active reset requests", 500);
        }
        if (activeForHouse) {
          existingRequest = activeForHouse as ResetReqRow;
        }
      }

      const resetCode = generateSixDigitResetCode();
      const codeSalt = generateSaltHex();
      const codeHash = await hashSecret(resetCode, codeSalt);

      let savedRequestId: string;
      if (existingRequest) {
        const { error: updateErr } = await adminClient
          .from("password_reset_requests")
          .update({
            status: "code_issued",
            code_hash: codeHash,
            code_salt: codeSalt,
            code_expires_at: expiresAt,
            code_attempts: 0,
            issued_by: callerUser.id,
            issued_at: nowIso,
            updated_at: nowIso,
          })
          .eq("id", existingRequest.id);

        if (updateErr) {
          console.error(
            "issue_password_reset_code update:",
            updateErr.code,
          );
          return jsonErr("Failed to issue reset code", 500);
        }
        savedRequestId = existingRequest.id;
      } else {
        const { data: insertedReq, error: insertErr } = await adminClient
          .from("password_reset_requests")
          .insert({
            user_id: hhUser.user_id,
            house_id: targetHouseId,
            status: "code_issued",
            code_hash: codeHash,
            code_salt: codeSalt,
            code_expires_at: expiresAt,
            code_attempts: 0,
            issued_by: callerUser.id,
            issued_at: nowIso,
            requested_at: nowIso,
            updated_at: nowIso,
          })
          .select("id")
          .single();

        if (insertErr || !insertedReq) {
          console.error(
            "issue_password_reset_code insert:",
            insertErr?.code,
          );
          return jsonErr(
            insertErr?.code === "23505"
              ? "An active password reset request already exists for this household. Please refresh and try again."
              : "Failed to issue reset code",
            insertErr?.code === "23505" ? 409 : 500,
          );
        }
        savedRequestId = String(insertedReq.id);
      }

      const { data: phoneId } = await adminClient
        .from("user_phone_identities")
        .select("phone_number")
        .eq("user_id", hhUser.user_id)
        .maybeSingle();

      const phone =
        (typeof phoneId?.phone_number === "string"
          ? phoneId.phone_number
          : null) ??
        (typeof house.phone_number === "string" ? house.phone_number : null) ??
        (typeof details?.phone_number === "string"
          ? details.phone_number
          : null);

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "issue_password_reset_code",
        summary: "Issued resident password reset code",
        target_type: "house",
        target_id: targetHouseId,
        target_label:
          typeof house.mahall_house_number === "string"
            ? house.mahall_house_number
            : null,
        metadata: {
          request_id: savedRequestId,
        },
      });

      return jsonOk({
        request_id: savedRequestId,
        house_id: targetHouseId,
        house_number: house.mahall_house_number,
        resident_name: details?.head_name ?? null,
        phone,
        reset_code: resetCode,
        code_expires_at: expiresAt,
      });
    }

    case "cancel_password_reset_request": {
      if (!isAdmin && caller.role !== "committee") {
        return jsonErr(
          "Forbidden: only active staff can cancel password reset requests",
          403,
        );
      }

      const requestId =
        typeof body.request_id === "string" ? body.request_id.trim() : "";
      if (!requestId || !UUID_RE.test(requestId)) {
        return jsonErr("'request_id' must be a valid UUID", 400);
      }

      const { data: existingReq, error: fetchErr } = await adminClient
        .from("password_reset_requests")
        .select("id, status")
        .eq("id", requestId)
        .maybeSingle();

      if (fetchErr) {
        console.error("cancel_password_reset_request fetch:", fetchErr.code);
        return jsonErr("Failed to load password reset request", 500);
      }
      if (!existingReq) {
        return jsonErr("Password reset request not found", 404);
      }
      if (!["pending", "code_issued"].includes(String(existingReq.status))) {
        return jsonErr(
          "Only pending or issued password reset requests can be cancelled",
          409,
        );
      }

      const nowIso = new Date().toISOString();
      const { error: cancelErr } = await adminClient
        .from("password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_by: callerUser.id,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("id", requestId);

      if (cancelErr) {
        console.error("cancel_password_reset_request update:", cancelErr.code);
        return jsonErr("Failed to cancel password reset request", 500);
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "cancel_password_reset_request",
        summary: "Cancelled resident password reset request",
        target_type: "password_reset_request",
        target_id: requestId,
      });

      return jsonOk({
        success: true,
        request_id: requestId,
        status: "cancelled",
      });
    }

    case "list_staff_password_reset_requests": {
      if (!isAdmin) {
        return jsonErr(
          "Forbidden: only active Admins can view committee password reset requests",
          403,
        );
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const sevenDaysAgoIso = new Date(
        nowMs - 7 * 24 * 60 * 60 * 1000,
      ).toISOString();

      // Auto-expire past-due issued codes before listing
      const { error: expireErr } = await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("status", "code_issued")
        .lte("code_expires_at", nowIso);

      if (expireErr) {
        console.error(
          "list_staff_password_reset_requests expire stale:",
          expireErr.code,
        );
      }

      const selectCols =
        "id, user_id, committee_member_id, status, code_expires_at, code_attempts, issued_by, issued_at, completed_at, cancelled_by, cancelled_at, requested_at, updated_at";

      const [
        { data: activeRows, error: activeErr },
        { data: recentRows, error: recentErr },
      ] = await Promise.all([
        adminClient
          .from("staff_password_reset_requests")
          .select(selectCols)
          .in("status", ["pending", "code_issued"])
          .order("requested_at", { ascending: false })
          .limit(200),
        adminClient
          .from("staff_password_reset_requests")
          .select(selectCols)
          .in("status", ["completed", "cancelled", "expired"])
          .gte("requested_at", sevenDaysAgoIso)
          .order("requested_at", { ascending: false })
          .limit(100),
      ]);

      if (activeErr || recentErr) {
        console.error(
          "list_staff_password_reset_requests query:",
          activeErr?.code ?? recentErr?.code,
        );
        return jsonErr("Failed to fetch committee password reset requests", 500);
      }

      const combinedRows = [...(activeRows ?? []), ...(recentRows ?? [])];
      if (combinedRows.length === 0) {
        return jsonOk({ requests: [] });
      }

      const cmIds = Array.from(
        new Set(
          combinedRows
            .map((r) => String(r.committee_member_id ?? ""))
            .filter((v) => v.length > 0),
        ),
      );

      const { data: cmRows, error: cmErr } = await adminClient
        .from("committee_members")
        .select("id, user_id, name, phone_number, role, is_active")
        .in("id", cmIds);

      if (cmErr) {
        console.error(
          "list_staff_password_reset_requests enrich:",
          cmErr.code,
        );
        return jsonErr("Failed to load committee member details", 500);
      }

      const cmMap = new Map<string, CMRow>();
      for (const m of (cmRows ?? []) as CMRow[]) {
        cmMap.set(String(m.id), m);
      }

      // Auto-cancel active requests belonging to deactivated or non-committee accounts
      const invalidActiveIds: string[] = [];
      for (const row of combinedRows) {
        const cm = cmMap.get(String(row.committee_member_id));
        const isActiveStatus = ["pending", "code_issued"].includes(
          String(row.status),
        );
        const isValidCommittee =
          cm !== undefined && cm.is_active === true && cm.role === "committee";
        if (isActiveStatus && !isValidCommittee) {
          invalidActiveIds.push(String(row.id));
        }
      }

      if (invalidActiveIds.length > 0) {
        await adminClient
          .from("staff_password_reset_requests")
          .update({
            status: "cancelled",
            code_hash: null,
            code_salt: null,
            cancelled_by: callerUser.id,
            cancelled_at: nowIso,
            updated_at: nowIso,
          })
          .in("id", invalidActiveIds)
          .in("status", ["pending", "code_issued"]);
      }

      const invalidIdSet = new Set(invalidActiveIds);
      const requests = combinedRows
        .filter((row) => {
          const cm = cmMap.get(String(row.committee_member_id));
          return !cm || cm.role !== "admin";
        })
        .map((row) => {
          const cm = cmMap.get(String(row.committee_member_id));
          const cancelledInCleanup = invalidIdSet.has(String(row.id));
          return {
            id: row.id,
            committee_member_id: row.committee_member_id,
            user_id: row.user_id,
            member_name: cm?.name ?? null,
            phone: cm?.phone_number ?? null,
            is_active: cm?.is_active ?? false,
            status: cancelledInCleanup ? "cancelled" : row.status,
            requested_at: row.requested_at,
            code_expires_at: cancelledInCleanup
              ? null
              : (row.code_expires_at ?? null),
            issued_at: row.issued_at ?? null,
            completed_at: row.completed_at ?? null,
            cancelled_at: cancelledInCleanup
              ? nowIso
              : (row.cancelled_at ?? null),
            code_attempts: row.code_attempts ?? 0,
          };
        });

      return jsonOk({ requests });
    }

    case "issue_staff_password_reset_code": {
      if (!isAdmin) {
        return jsonErr(
          "Forbidden: only active Admins can issue committee password reset codes",
          403,
        );
      }

      const rawRequestId =
        typeof body.request_id === "string" ? body.request_id.trim() : "";
      const rawCommitteeMemberId =
        typeof body.committee_member_id === "string"
          ? body.committee_member_id.trim()
          : "";

      if (!rawRequestId && !rawCommitteeMemberId) {
        return jsonErr("'request_id' or 'committee_member_id' is required", 400);
      }
      if (rawRequestId && !UUID_RE.test(rawRequestId)) {
        return jsonErr("'request_id' must be a valid UUID", 400);
      }
      if (rawCommitteeMemberId && !UUID_RE.test(rawCommitteeMemberId)) {
        return jsonErr("'committee_member_id' must be a valid UUID", 400);
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const expiresAt = new Date(nowMs + 30 * 60 * 1000).toISOString();

      type StaffResetReqRow = {
        id: string;
        user_id: string;
        committee_member_id: string;
        status: string;
        code_expires_at: string | null;
      };
      let targetCommitteeMemberId = rawCommitteeMemberId;
      let existingRequest: StaffResetReqRow | null = null;

      if (rawRequestId) {
        const { data: reqRow, error: reqFetchErr } = await adminClient
          .from("staff_password_reset_requests")
          .select("id, user_id, committee_member_id, status, code_expires_at")
          .eq("id", rawRequestId)
          .maybeSingle();

        if (reqFetchErr) {
          console.error(
            "issue_staff_password_reset_code fetch request:",
            reqFetchErr.code,
          );
          return jsonErr("Failed to load committee password reset request", 500);
        }
        if (!reqRow) {
          return jsonErr("Committee password reset request not found", 404);
        }
        if (
          targetCommitteeMemberId &&
          targetCommitteeMemberId !== reqRow.committee_member_id
        ) {
          return jsonErr(
            "'committee_member_id' does not match the specified reset request",
            400,
          );
        }
        targetCommitteeMemberId = String(reqRow.committee_member_id);
        existingRequest = reqRow as StaffResetReqRow;
      }

      const { data: targetMember, error: targetErr } = await adminClient
        .from("committee_members")
        .select("id, user_id, name, phone_number, role, is_active")
        .eq("id", targetCommitteeMemberId)
        .maybeSingle<CMRow>();

      if (targetErr) {
        console.error(
          "issue_staff_password_reset_code member lookup:",
          targetErr.code,
        );
        return jsonErr("Failed to verify committee member account", 500);
      }
      if (!targetMember) {
        return jsonErr("Committee member not found", 404);
      }
      if (targetMember.role === "admin") {
        return jsonErr(
          "Admin accounts cannot reset passwords via committee recovery codes",
          403,
        );
      }
      if (!targetMember.is_active || targetMember.role !== "committee") {
        // Cancel any active requests on inactive member cleanly
        await adminClient
          .from("staff_password_reset_requests")
          .update({
            status: "cancelled",
            code_hash: null,
            code_salt: null,
            cancelled_by: callerUser.id,
            cancelled_at: nowIso,
            updated_at: nowIso,
          })
          .eq("user_id", targetMember.user_id)
          .in("status", ["pending", "code_issued"]);

        return jsonErr(
          "Password reset codes can only be issued for active committee members",
          400,
        );
      }

      // Expire any past-due issued code on this user cleanly
      await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "expired",
          code_hash: null,
          code_salt: null,
          updated_at: nowIso,
        })
        .eq("user_id", targetMember.user_id)
        .eq("status", "code_issued")
        .lte("code_expires_at", nowIso);

      if (existingRequest) {
        const isExpiredAlready =
          existingRequest.status === "code_issued" &&
          existingRequest.code_expires_at !== null &&
          Date.parse(existingRequest.code_expires_at) <= nowMs;
        if (
          isExpiredAlready ||
          !["pending", "code_issued"].includes(existingRequest.status)
        ) {
          return jsonErr(
            "This password reset request is already closed. Issue a new code directly if needed.",
            409,
          );
        }
      } else {
        const { data: activeForUser, error: activeErr } = await adminClient
          .from("staff_password_reset_requests")
          .select("id, user_id, committee_member_id, status, code_expires_at")
          .eq("user_id", targetMember.user_id)
          .in("status", ["pending", "code_issued"])
          .maybeSingle();

        if (activeErr) {
          console.error(
            "issue_staff_password_reset_code active lookup:",
            activeErr.code,
          );
          return jsonErr("Failed to check active committee reset requests", 500);
        }
        if (activeForUser) {
          existingRequest = activeForUser as StaffResetReqRow;
        }
      }

      const resetCode = generateSixDigitResetCode();
      const codeSalt = generateSaltHex();
      const codeHash = await hashSecret(resetCode, codeSalt);

      let savedRequestId: string;
      if (existingRequest) {
        const { error: updateErr } = await adminClient
          .from("staff_password_reset_requests")
          .update({
            status: "code_issued",
            code_hash: codeHash,
            code_salt: codeSalt,
            code_expires_at: expiresAt,
            code_attempts: 0,
            issued_by: callerUser.id,
            issued_at: nowIso,
            updated_at: nowIso,
          })
          .eq("id", existingRequest.id);

        if (updateErr) {
          console.error(
            "issue_staff_password_reset_code update:",
            updateErr.code,
          );
          return jsonErr("Failed to issue committee reset code", 500);
        }
        savedRequestId = existingRequest.id;
      } else {
        const { data: insertedReq, error: insertErr } = await adminClient
          .from("staff_password_reset_requests")
          .insert({
            user_id: targetMember.user_id,
            committee_member_id: targetMember.id,
            status: "code_issued",
            code_hash: codeHash,
            code_salt: codeSalt,
            code_expires_at: expiresAt,
            code_attempts: 0,
            issued_by: callerUser.id,
            issued_at: nowIso,
            requested_at: nowIso,
            updated_at: nowIso,
          })
          .select("id")
          .single();

        if (insertErr || !insertedReq) {
          console.error(
            "issue_staff_password_reset_code insert:",
            insertErr?.code,
          );
          return jsonErr(
            insertErr?.code === "23505"
              ? "An active password reset request already exists for this committee member. Please refresh and try again."
              : "Failed to issue committee reset code",
            insertErr?.code === "23505" ? 409 : 500,
          );
        }
        savedRequestId = String(insertedReq.id);
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "issue_staff_password_reset_code",
        summary: "Issued committee password reset code",
        target_type: "committee_member",
        target_id: targetMember.id,
        target_label: targetMember.name,
        metadata: {
          request_id: savedRequestId,
        },
      });

      return jsonOk({
        request_id: savedRequestId,
        committee_member_id: targetMember.id,
        user_id: targetMember.user_id,
        member_name: targetMember.name,
        phone: targetMember.phone_number,
        reset_code: resetCode,
        code_expires_at: expiresAt,
      });
    }

    case "cancel_staff_password_reset_request": {
      if (!isAdmin) {
        return jsonErr(
          "Forbidden: only active Admins can cancel committee password reset requests",
          403,
        );
      }

      const requestId =
        typeof body.request_id === "string" ? body.request_id.trim() : "";
      if (!requestId || !UUID_RE.test(requestId)) {
        return jsonErr("'request_id' must be a valid UUID", 400);
      }

      const { data: existingReq, error: fetchErr } = await adminClient
        .from("staff_password_reset_requests")
        .select("id, status")
        .eq("id", requestId)
        .maybeSingle();

      if (fetchErr) {
        console.error(
          "cancel_staff_password_reset_request fetch:",
          fetchErr.code,
        );
        return jsonErr("Failed to load committee password reset request", 500);
      }
      if (!existingReq) {
        return jsonErr("Committee password reset request not found", 404);
      }
      if (!["pending", "code_issued"].includes(String(existingReq.status))) {
        return jsonErr(
          "Only pending or issued committee reset requests can be cancelled",
          409,
        );
      }

      const nowIso = new Date().toISOString();
      const { error: cancelErr } = await adminClient
        .from("staff_password_reset_requests")
        .update({
          status: "cancelled",
          code_hash: null,
          code_salt: null,
          cancelled_by: callerUser.id,
          cancelled_at: nowIso,
          updated_at: nowIso,
        })
        .eq("id", requestId);

      if (cancelErr) {
        console.error(
          "cancel_staff_password_reset_request update:",
          cancelErr.code,
        );
        return jsonErr("Failed to cancel committee password reset request", 500);
      }

      await recordCommitteeActivity(adminClient, caller, callerUser, {
        category: "account",
        action: "cancel_staff_password_reset_request",
        summary: "Cancelled committee password reset request",
        target_type: "staff_password_reset_request",
        target_id: requestId,
      });

      return jsonOk({
        success: true,
        request_id: requestId,
        status: "cancelled",
      });
    }

    case "universal_search": {
      if (
        !callerUser?.id ||
        !caller.is_active ||
        (!isAdmin && caller.role !== "committee")
      ) {
        return jsonErr(
          "Forbidden: active Admin or Committee account required",
          403,
        );
      }

      const parsedFilters = sanitizeUniversalSearchFilters(body.filters);
      if (!parsedFilters.ok) {
        return jsonErr(parsedFilters.error, 400);
      }

      const { data: searchData, error: searchErr } = await adminClient.rpc(
        "staff_universal_search",
        {
          p_staff_user_id: callerUser.id,
          p_filters: parsedFilters.filters,
        },
      );

      if (searchErr) {
        const errCode =
          typeof searchErr.code === "string" ? searchErr.code.trim() : "unknown";
        console.error("staff universal_search rpc error:", { code: errCode });
        if (errCode === "42501") {
          return jsonErr(
            "Forbidden: active Admin or Committee account required",
            403,
          );
        }
        if (errCode === "22023") {
          return jsonErr("Invalid filter parameters provided", 400);
        }
        return jsonErr("Failed to execute universal search", 500);
      }

      const payload =
        searchData && typeof searchData === "object" && !Array.isArray(searchData)
          ? (searchData as Record<string, unknown>)
          : {};
      return jsonOk({ ok: true, ...payload });
    }

    case "list_committee_activity_logs": {
      return await handleListCommitteeActivityLogs(adminClient, {
        isAdmin,
        body,
        jsonOk,
        jsonErr,
      });
    }

    // Unknown action
    default:
      return jsonErr(
        `Unknown action '${action}'. Valid: profile | dashboard_summary | remove_household | archive_house | approve_household | submit_household | designate_approved_existing_head | transfer_household_head | add_legacy_approved_head | add_legacy_approved_family_member | reconcile_expected_member_count | list_households | get_household | get_member | save_house_details | save_member | update_member | delete_member | export_backup | list | create | update | remove | retry_auth_cleanup | reset_password | change_own_password | list_password_reset_requests | issue_password_reset_code | cancel_password_reset_request | list_staff_password_reset_requests | issue_staff_password_reset_code | cancel_staff_password_reset_request | universal_search | list_committee_activity_logs`,
        400,
      );
  }
});
