// manage-committee-members/head_transfer.ts
// Shared staff authorization + atomic Household Head transfer handler for
// manage-committee-members. Uses pure structural interfaces so it can be
// type-checked and unit-tested cleanly without network imports.

export type StaffRole = "committee" | "admin";

export interface StaffCallerRow {
  id: string;
  name: string;
  phone_number: string;
  role: StaffRole;
  is_active: boolean;
  user_id: string;
}

export interface StaffAuthUserLike {
  id: string;
  email?: string;
}

export interface RpcErrorLike {
  code?: string | null;
  message?: string | null;
}

export interface AdminClientForHeadTransfer {
  auth: {
    getUser(jwt: string): Promise<{
      data: { user: StaffAuthUserLike | null };
      error: { message?: string } | null;
    }>;
  };
  from(table: string): {
    select(columns?: string): {
      eq(column: string, value: unknown): {
        maybeSingle<T = Record<string, unknown>>(): PromiseLike<{
          data: T | null;
          error: { message?: string } | null;
        }>;
      };
    };
  };
  rpc(
    fn: string,
    params?: Record<string, unknown>,
  ): PromiseLike<{
    data: unknown;
    error: RpcErrorLike | null;
  }>;
}

export type JsonOkFn = (
  body: unknown,
  status?: number,
  additionalHeaders?: Record<string, string>,
) => Response;

export type JsonErrFn = (
  message: string,
  status?: number,
  additionalHeaders?: Record<string, string>,
  extraFields?: Record<string, unknown>,
) => Response;

export const HEAD_TRANSFER_ERROR_CODES = {
  unauthorized: "UNAUTHORIZED_STAFF",
  invalidRequest: "INVALID_HEAD_TRANSFER_REQUEST",
  staleVersion: "STALE_HEAD_TRANSFER_VERSION",
  temporaryContention: "TEMPORARY_DATABASE_CONTENTION",
  targetNotFound: "TRANSFER_TARGET_NOT_FOUND",
  uniquenessConflict: "HEAD_UNIQUENESS_CONFLICT",
  invalidSuccessorGender: "INVALID_SUCCESSOR_GENDER",
  invalidSuccessorName: "INVALID_SUCCESSOR_NAME",
  noCurrentHead: "NO_CURRENT_HEAD",
  ambiguousLegacyHead: "AMBIGUOUS_LEGACY_HEAD",
  legacyHeadNeedsResolution: "LEGACY_HEAD_RESOLUTION_REQUIRED",
  ineligibleStatus: "INELIGIBLE_HOUSEHOLD_STATUS",
  statusInconsistency: "HOUSEHOLD_STATUS_INCONSISTENT",
  wardConflict: "WARD_RECONCILIATION_REQUIRED",
  localityConflict: "LOCALITY_RECONCILIATION_REQUIRED",
  invalidMemberAgeOrDob: "INVALID_MEMBER_AGE_OR_DOB",
  multipleDetailsRecords: "MULTIPLE_HOUSEHOLD_DETAILS",
  completenessInvariantFailed: "HEAD_TRANSFER_COMPLETENESS_FAILED",
  preconditionFailed: "TRANSFER_PRECONDITION_FAILED",
  transferFailed: "HEAD_TRANSFER_FAILED",
} as const;

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const ALLOWED_TRANSFER_BODY_KEYS = new Set<string>([
  "action",
  "house_id",
  "previous_head_member_id",
  "new_head_member_id",
  "previous_head_new_relation",
  "expected_previous_head_row_version",
  "expected_new_head_row_version",
  "expected_details_row_version",
  "transfer_reason",
]);

function isCanonicalUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_REGEX.test(value.trim());
}

function parseRequiredPositiveRowVersion(
  value: unknown,
  fieldName: string,
): { ok: true; value: number } | { ok: false; error: string } {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 1) {
    return {
      ok: false,
      error: `Valid integer '${fieldName}' is required`,
    };
  }
  return { ok: true, value };
}

function parseOptionalPositiveRowVersion(
  value: unknown,
  fieldName: string,
): { ok: true; value: number | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  return parseRequiredPositiveRowVersion(value, fieldName);
}

export async function resolveAuthorizedStaffCaller(
  adminClient: Pick<AdminClientForHeadTransfer, "auth" | "from">,
  req: Request,
  jsonErr: JsonErrFn,
): Promise<
  | {
      ok: true;
      callerUser: StaffAuthUserLike;
      caller: StaffCallerRow;
      isAdmin: boolean;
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
  const callerJwt = authHeader.slice(7).trim();
  if (!callerJwt) {
    return {
      ok: false,
      response: jsonErr("Missing or malformed Authorization header", 401),
    };
  }

  let userResult: {
    data: { user: StaffAuthUserLike | null };
    error: { message?: string } | null;
  };
  try {
    userResult = await adminClient.auth.getUser(callerJwt);
  } catch {
    return {
      ok: false,
      response: jsonErr("Unauthorized", 401),
    };
  }

  const callerUser = userResult?.data?.user ?? null;
  if (userResult?.error || !callerUser || !isCanonicalUuid(callerUser.id)) {
    return {
      ok: false,
      response: jsonErr("Unauthorized", 401),
    };
  }

  let caller: StaffCallerRow | null = null;
  let callerErr: { message?: string } | null = null;
  try {
    const queryResult = await adminClient
      .from("committee_members")
      .select("id, name, phone_number, role, is_active, user_id")
      .eq("user_id", callerUser.id)
      .maybeSingle<StaffCallerRow>();
    caller = queryResult.data;
    callerErr = queryResult.error;
  } catch {
    return {
      ok: false,
      response: jsonErr("Server error during authorization", 500),
    };
  }

  if (callerErr) {
    console.error("caller lookup:", callerErr.message ?? "unknown");
    return {
      ok: false,
      response: jsonErr("Server error during authorization", 500),
    };
  }
  if (!caller) {
    return {
      ok: false,
      response: jsonErr("Forbidden: not a committee member", 403),
    };
  }
  if (!caller.is_active) {
    return {
      ok: false,
      response: jsonErr("Forbidden: account is deactivated", 403),
    };
  }
  if (caller.role !== "admin" && caller.role !== "committee") {
    return {
      ok: false,
      response: jsonErr("Forbidden: invalid staff role", 403),
    };
  }

  return {
    ok: true,
    callerUser,
    caller,
    isAdmin: caller.role === "admin",
  };
}

function isWardConflictMessage(lower: string): boolean {
  return (
    lower.includes("stored household ward") ||
    lower.includes("official house ward") ||
    lower.includes("submitted ward")
  );
}

function isLocalityConflictMessage(lower: string): boolean {
  return (
    lower.includes("stored household locality") ||
    lower.includes("official house locality") ||
    lower.includes("submitted locality")
  );
}

export const DESIGNATION_ERROR_CODES = {
  nameMismatch: "HEAD_NAME_MISMATCH",
  invalidGender: "MEMBER_GENDER_INVALID",
  staleVersion: "STALE_MEMBER_ROW_VERSION",
  headExists: "HOUSEHOLD_HEAD_EXISTS",
  legacyHeadNeedsResolution: "LEGACY_HEAD_RESOLUTION_REQUIRED",
  householdIneligible: "HOUSEHOLD_NO_LONGER_ELIGIBLE",
  memberIneligible: "MEMBER_NOT_FOUND_OR_INELIGIBLE",
  unauthorized: "UNAUTHORIZED_STAFF",
  invalidRequest: "INVALID_DESIGNATION_REQUEST",
} as const;

export function designationError(
  code: string,
  status: number,
  extraFields: Record<string, unknown> = {},
  jsonErrFn: JsonErrFn,
  message = "The Head designation could not be completed.",
): Response {
  return jsonErrFn(
    message,
    status,
    {},
    { code, ...extraFields },
  );
}

export function mapDesignationRpcError(
  rpcErr: RpcErrorLike,
  jsonErrFn: JsonErrFn,
): Response {
  const sqlState = typeof rpcErr.code === "string"
    ? rpcErr.code.trim().toUpperCase()
    : "UNKNOWN";
  const message = typeof rpcErr.message === "string"
    ? rpcErr.message.trim()
    : "";
  console.error("designate approved existing Head RPC error:", sqlState);

  if (sqlState === "42501") {
    return designationError(
      DESIGNATION_ERROR_CODES.unauthorized,
      403,
      {},
      jsonErrFn,
    );
  }
  if (sqlState === "40001") {
    return designationError(
      DESIGNATION_ERROR_CODES.staleVersion,
      409,
      { conflict: true, retryable: false },
      jsonErrFn,
    );
  }
  if (sqlState === "40P01") {
    return designationError(
      "TEMPORARY_DATABASE_CONTENTION",
      409,
      { retryable: true },
      jsonErrFn,
    );
  }
  if (
    sqlState === "23505" &&
    message === "A different Household Head record already exists"
  ) {
    return designationError(
      DESIGNATION_ERROR_CODES.headExists,
      409,
      { conflict: true },
      jsonErrFn,
    );
  }
  if (sqlState === "P0002") {
    if (message === "Member record was not found in this household") {
      return designationError(
        DESIGNATION_ERROR_CODES.memberIneligible,
        404,
        { conflict: true },
        jsonErrFn,
      );
    }
    if (
      message === "Exactly one household details record is required" ||
      message === "Household details record was not found"
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.householdIneligible,
        409,
        { conflict: true },
        jsonErrFn,
      );
    }
  }
  if (sqlState === "P0004") {
    if (
      message ===
        "The existing member must have a valid gender before Head designation"
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.invalidGender,
        409,
        {},
        jsonErrFn,
      );
    }
    if (
      message === "Existing member name must match the household Head name"
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.nameMismatch,
        409,
        {},
        jsonErrFn,
      );
    }
    if (
      message ===
        "Existing Head designation is restricted to Approved households" ||
      message === "This correction requires a configured expected member count"
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.householdIneligible,
        409,
        { conflict: true },
        jsonErrFn,
      );
    }
    if (
      message ===
        "Only a member with a NULL or blank relation can be designated as Head" ||
      message === "The existing member must have a non-empty full name"
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.memberIneligible,
        409,
        { conflict: true },
        jsonErrFn,
      );
    }
    if (
      message ===
        'Legacy incomplete Head ("hea") record exists for this household'
    ) {
      return designationError(
        DESIGNATION_ERROR_CODES.legacyHeadNeedsResolution,
        409,
        { conflict: true },
        jsonErrFn,
        'Another member in this household has an incomplete legacy "hea" relationship. Resolve or replace that record using Set as Household Head instead.',
      );
    }
  }
  if (sqlState === "23514") {
    return designationError(
      DESIGNATION_ERROR_CODES.householdIneligible,
      409,
      { conflict: true },
      jsonErrFn,
    );
  }
  if (sqlState === "22023") {
    return designationError(
      DESIGNATION_ERROR_CODES.invalidRequest,
      400,
      {},
      jsonErrFn,
    );
  }

  return designationError("UNKNOWN_DESIGNATION_ERROR", 500, {}, jsonErrFn);
}

export const HEALTH_BOOLEAN_FIELDS = [
  "is_bedridden",
  "has_cancer",
  "has_kidney_disease",
  "has_serious_illness",
  "has_disability_over_40_percent",
  "has_other_health_condition",
] as const;

export const ADDITIONAL_BOOLEAN_FIELDS = [
  "is_orphan_under_18",
  "interested_in_blood_donation",
  "wants_competitive_exam_training",
] as const;

export const ALLOWED_GENDERS = ["Male", "Female", "Other"] as const;
export const ALLOWED_MARITAL_STATUSES = [
  "Single",
  "Married",
  "Divorced",
  "Widowed",
] as const;

export const ALLOWED_UNMARRIED_AFTER_30_OPTIONS = [
  "Yes",
  "No",
  "Not Applicable",
] as const;

const UNMARRIED_ELIGIBLE_MARITAL_STATUSES = new Set([
  "single",
  "divorced",
  "widowed",
]);

export const ALLOWED_EDUCATION_STATUSES = [
  "Currently Studying",
  "Completed / Passed Out",
] as const;

export const ALLOWED_BLOOD_GROUPS = [
  "A+",
  "A-",
  "B+",
  "B-",
  "AB+",
  "AB-",
  "O+",
  "O-",
] as const;

const LEGACY_HEAD_ALLOWED_KEYS = new Set<string>([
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
  "is_bedridden",
  "has_cancer",
  "has_kidney_disease",
  "has_serious_illness",
  "has_disability_over_40_percent",
  "has_other_health_condition",
  "other_health_condition_details",
  "is_orphan_under_18",
  "blood_group",
  "interested_in_blood_donation",
  "wants_competitive_exam_training",
  "remarks",
]);

export function isBlankOrNilEducation(value: unknown): boolean {
  if (value === null || value === undefined) return true;
  if (typeof value !== "string") return false;
  const trimmed = value.trim();
  return trimmed.length === 0 || trimmed.toLowerCase() === "nil";
}

export function normalizeEducationTextValue(
  rawValue: unknown,
  maxLength = 300,
): { ok: true; value: string | null } | { ok: false; error: string } {
  const parsed = parseOptionalTrimmedText(rawValue, "education", maxLength);
  if (!parsed.ok) return parsed;
  if (parsed.value !== null) {
    const lower = parsed.value.toLowerCase();
    if (lower === "nil") {
      return { ok: true, value: "NIL" };
    }
    if (lower === "others") {
      return { ok: true, value: "Others" };
    }
  }
  return parsed;
}

export function parseOptionalEducationStatus(
  rawValue: unknown,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (rawValue === null) {
    return { ok: true, value: null };
  }
  if (typeof rawValue !== "string") {
    return {
      ok: false,
      error: "'education_status' must be a string or null",
    };
  }
  const trimmed = rawValue.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if ((ALLOWED_EDUCATION_STATUSES as readonly string[]).includes(trimmed)) {
    return { ok: true, value: trimmed };
  }
  return {
    ok: false,
    error:
      "'education_status' must be Currently Studying, Completed / Passed Out, or null",
  };
}

export const ALLOWED_OCCUPATION_PRESETS = [
  "Coolie",
  "Abroad",
  "Government",
  "Semi-Government",
  "Business",
  "Private",
  "Others",
  "NIL",
] as const;

const OCCUPATION_PRESET_BY_LOWER = new Map<string, string>(
  ALLOWED_OCCUPATION_PRESETS.map((preset) => [preset.toLowerCase(), preset]),
);

export function isBlankOrNilOccupation(value: unknown): boolean {
  if (value === null || value === undefined) return true;
  if (typeof value !== "string") return false;
  const trimmed = value.trim();
  return trimmed.length === 0 || trimmed.toLowerCase() === "nil";
}

export function normalizeOccupationTextValue(
  rawValue: unknown,
  maxLength = 300,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (rawValue === null || rawValue === undefined) {
    return { ok: true, value: null };
  }
  if (typeof rawValue !== "string") {
    return { ok: false, error: "occupation must be a string" };
  }
  const trimmed = rawValue.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if (trimmed.length > maxLength) {
    return {
      ok: false,
      error: `occupation must not exceed ${maxLength} characters`,
    };
  }
  const canonicalPreset = OCCUPATION_PRESET_BY_LOWER.get(trimmed.toLowerCase());
  return { ok: true, value: canonicalPreset ?? trimmed };
}

export function parseOptionalOccupationDetails(
  rawValue: unknown,
  maxLength = 100,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (rawValue === null || rawValue === undefined) {
    return { ok: true, value: null };
  }
  if (typeof rawValue !== "string") {
    return { ok: false, error: "occupation_details must be a string" };
  }
  const trimmed = rawValue.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if (trimmed.length > maxLength) {
    return {
      ok: false,
      error: `occupation_details must not exceed ${maxLength} characters`,
    };
  }
  return { ok: true, value: trimmed };
}

export function applyStaffOccupationUpdateRules(
  sanitized: Record<string, unknown>,
): { ok: true; updates: Record<string, unknown> } | { ok: false; error: string } {
  const effectiveEducationStatus =
    typeof sanitized.education_status === "string"
      ? sanitized.education_status.trim().toLowerCase()
      : "";

  if (effectiveEducationStatus === "currently studying") {
    sanitized.occupation = null;
    sanitized.occupation_details = null;
    return { ok: true, updates: sanitized };
  }

  if (
    Object.prototype.hasOwnProperty.call(sanitized, "occupation") &&
    isBlankOrNilOccupation(sanitized.occupation)
  ) {
    sanitized.occupation_details = null;
    return { ok: true, updates: sanitized };
  }

  if (
    typeof sanitized.occupation === "string" &&
    sanitized.occupation.trim().toLowerCase() === "others" &&
    (typeof sanitized.occupation_details !== "string" ||
      sanitized.occupation_details.trim().length === 0)
  ) {
    return {
      ok: false,
      error: "Please specify occupation details when Occupation is Others",
    };
  }

  return { ok: true, updates: sanitized };
}

export function getTodayIsoInIndia(): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Kolkata",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(new Date());
}

export function parseOptionalTrimmedText(
  value: unknown,
  fieldName: string,
  maxLength = 150,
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
  if (trimmed.length > maxLength) {
    return {
      ok: false,
      error: `'${fieldName}' must not exceed ${maxLength} characters`,
    };
  }
  return { ok: true, value: trimmed };
}

export function parseOptionalTriStateBoolean(
  value: unknown,
  fieldName: string,
): { ok: true; value: boolean | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  if (typeof value === "boolean") {
    return { ok: true, value };
  }
  return {
    ok: false,
    error: `'${fieldName}' must be a boolean or null`,
  };
}

export function parseOptionalUnmarriedAfter30(
  value: unknown,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  if (typeof value !== "string") {
    return {
      ok: false,
      error: "'unmarried_after_30' must be Yes, No, Not Applicable, or null",
    };
  }
  const trimmed = value.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if ((ALLOWED_UNMARRIED_AFTER_30_OPTIONS as readonly string[]).includes(trimmed)) {
    return { ok: true, value: trimmed };
  }
  return {
    ok: false,
    error: "'unmarried_after_30' must be Yes, No, Not Applicable, or null",
  };
}

export function applyUnmarriedAfter30MaritalRule(
  record: Record<string, unknown>,
): void {
  const rawMarital = record.marital_status;
  const normalized =
    typeof rawMarital === "string" ? rawMarital.trim().toLowerCase() : "";
  if (!UNMARRIED_ELIGIBLE_MARITAL_STATUSES.has(normalized)) {
    record.unmarried_after_30 = null;
  }
}

export function parseOptionalBloodGroup(
  value: unknown,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  if (typeof value !== "string") {
    return {
      ok: false,
      error: "'blood_group' must be a valid blood group or null",
    };
  }
  const trimmed = value.trim();
  if (trimmed.length === 0) {
    return { ok: true, value: null };
  }
  if ((ALLOWED_BLOOD_GROUPS as readonly string[]).includes(trimmed)) {
    return { ok: true, value: trimmed };
  }
  return {
    ok: false,
    error:
      "'blood_group' must be one of A+, A-, B+, B-, AB+, AB-, O+, O- or null",
  };
}

export function validateAndSanitizeLegacyMemberPayload(
  rawMember: unknown,
  options: { requireHead: boolean },
): { ok: true; payload: Record<string, unknown> } | { ok: false; error: string } {
  const { requireHead } = options;
  if (
    typeof rawMember !== "object" ||
    rawMember === null ||
    Array.isArray(rawMember)
  ) {
    return { ok: false, error: "'member' must be a JSON object" };
  }
  const input = rawMember as Record<string, unknown>;
  for (const key of Object.keys(input)) {
    if (!LEGACY_HEAD_ALLOWED_KEYS.has(key)) {
      return { ok: false, error: `Unsupported member field '${key}'` };
    }
  }

  const sanitized: Record<string, unknown> = {};
  const subjectLabel = requireHead ? "Head" : "Member";

  if (
    typeof input.full_name !== "string" ||
    input.full_name.trim().length === 0
  ) {
    return { ok: false, error: `${subjectLabel} 'full_name' is required` };
  }
  sanitized.full_name = input.full_name.trim();

  if (typeof input.gender !== "string") {
    return {
      ok: false,
      error: `${subjectLabel} 'gender' is required (Male, Female, or Other)`,
    };
  }
  const genderTrimmed = input.gender.trim();
  if (!(ALLOWED_GENDERS as readonly string[]).includes(genderTrimmed)) {
    return {
      ok: false,
      error: `${subjectLabel} 'gender' must be Male, Female, or Other`,
    };
  }
  sanitized.gender = genderTrimmed;

  if (requireHead) {
    if (input.relation !== undefined && input.relation !== null) {
      if (typeof input.relation !== "string") {
        return { ok: false, error: "Head 'relation' must be 'Head'" };
      }
      const relNorm = input.relation.trim().toLowerCase();
      if (relNorm.length > 0 && relNorm !== "head") {
        return {
          ok: false,
          error: "Legacy approved head record must have relation 'Head'",
        };
      }
    }
    sanitized.relation = "Head";
  } else {
    if (
      typeof input.relation !== "string" ||
      input.relation.trim().length === 0
    ) {
      return {
        ok: false,
        error: "Member 'relation' to Head is required (cannot be blank)",
      };
    }
    const trimmedRel = input.relation.trim();
    if (trimmedRel.length > 80) {
      return {
        ok: false,
        error: "Member 'relation' must not exceed 80 characters",
      };
    }
    if (trimmedRel.toLowerCase() === "head") {
      return {
        ok: false,
        error:
          "Relation cannot be 'Head' here. Use 'add_legacy_approved_head' to add the Household Head.",
      };
    }
    if (trimmedRel.toLowerCase() === "hea") {
      return {
        ok: false,
        error:
          'Relation cannot be incomplete value "hea". Enter a full family relationship instead.',
      };
    }
    sanitized.relation = trimmedRel;
  }

  if (Object.prototype.hasOwnProperty.call(input, "date_of_birth")) {
    const rawDob = input.date_of_birth;
    if (
      rawDob === null ||
      (typeof rawDob === "string" && rawDob.trim().length === 0)
    ) {
      sanitized.date_of_birth = null;
    } else if (typeof rawDob === "string") {
      const dobTrimmed = rawDob.trim();
      const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dobTrimmed);
      if (!match) {
        return {
          ok: false,
          error: "'date_of_birth' must be in YYYY-MM-DD format",
        };
      }
      const year = Number(match[1]);
      const month = Number(match[2]);
      const day = Number(match[3]);
      const parsedDate = new Date(Date.UTC(year, month - 1, day));
      if (
        parsedDate.getUTCFullYear() !== year ||
        parsedDate.getUTCMonth() + 1 !== month ||
        parsedDate.getUTCDate() !== day
      ) {
        return {
          ok: false,
          error: "'date_of_birth' is not a valid calendar date",
        };
      }
      if (dobTrimmed > getTodayIsoInIndia()) {
        return { ok: false, error: "'date_of_birth' cannot be in the future" };
      }
      sanitized.date_of_birth = dobTrimmed;
    } else {
      return {
        ok: false,
        error: "'date_of_birth' must be a YYYY-MM-DD string or null",
      };
    }
  }

  if (Object.prototype.hasOwnProperty.call(input, "age")) {
    const rawAge = input.age;
    if (rawAge === null) {
      sanitized.age = null;
    } else if (
      typeof rawAge === "number" &&
      Number.isSafeInteger(rawAge) &&
      rawAge >= 0 &&
      rawAge <= 130
    ) {
      sanitized.age = rawAge;
    } else {
      return {
        ok: false,
        error: "'age' must be a whole number from 0 to 130 or null",
      };
    }
  }

  if (Object.prototype.hasOwnProperty.call(input, "marital_status")) {
    const rawMarital = input.marital_status;
    if (rawMarital === null) {
      sanitized.marital_status = null;
    } else if (typeof rawMarital === "string") {
      const trimmed = rawMarital.trim();
      if (trimmed.length === 0) {
        sanitized.marital_status = null;
      } else if (
        (ALLOWED_MARITAL_STATUSES as readonly string[]).includes(trimmed)
      ) {
        sanitized.marital_status = trimmed;
      } else {
        return {
          ok: false,
          error:
            "'marital_status' must be Single, Married, Divorced, Widowed, or null",
        };
      }
    } else {
      return { ok: false, error: "'marital_status' must be a string or null" };
    }
  }

  if (Object.prototype.hasOwnProperty.call(input, "unmarried_after_30")) {
    const parsedUnmarried = parseOptionalUnmarriedAfter30(
      input.unmarried_after_30,
    );
    if (!parsedUnmarried.ok) return parsedUnmarried;
    sanitized.unmarried_after_30 = parsedUnmarried.value;
  }

  if (
    Object.prototype.hasOwnProperty.call(sanitized, "marital_status") ||
    Object.prototype.hasOwnProperty.call(sanitized, "unmarried_after_30")
  ) {
    applyUnmarriedAfter30MaritalRule(sanitized);
  }

  if (Object.prototype.hasOwnProperty.call(input, "education")) {
    const parsedEdu = normalizeEducationTextValue(input.education, 300);
    if (!parsedEdu.ok) return parsedEdu;
    sanitized.education = parsedEdu.value;
  }

  if (Object.prototype.hasOwnProperty.call(input, "education_details")) {
    const parsedDetails = parseOptionalTrimmedText(
      input.education_details,
      "education_details",
      100,
    );
    if (!parsedDetails.ok) return parsedDetails;
    sanitized.education_details = parsedDetails.value;
  }

  if (Object.prototype.hasOwnProperty.call(input, "education_status")) {
    const parsedEduStatus = parseOptionalEducationStatus(
      input.education_status,
    );
    if (!parsedEduStatus.ok) return parsedEduStatus;
    sanitized.education_status = parsedEduStatus.value;
  }

  if (isBlankOrNilEducation(sanitized.education)) {
    if (Object.prototype.hasOwnProperty.call(sanitized, "education_status")) {
      sanitized.education_status = null;
    }
    if (Object.prototype.hasOwnProperty.call(sanitized, "education_details")) {
      sanitized.education_details = null;
    }
  } else if (
    typeof sanitized.education === "string" &&
    sanitized.education.trim().toLowerCase() === "others" &&
    (typeof sanitized.education_details !== "string" ||
      sanitized.education_details.trim().length === 0)
  ) {
    return {
      ok: false,
      error: "Please specify education or course when Education is Others",
    };
  }

  if (Object.prototype.hasOwnProperty.call(input, "occupation")) {
    const parsedOccupation = normalizeOccupationTextValue(input.occupation);
    if (!parsedOccupation.ok) return parsedOccupation;
    sanitized.occupation = parsedOccupation.value;
  }

  if (Object.prototype.hasOwnProperty.call(input, "occupation_details")) {
    const parsedOccupationDetails = parseOptionalOccupationDetails(
      input.occupation_details,
    );
    if (!parsedOccupationDetails.ok) return parsedOccupationDetails;
    sanitized.occupation_details = parsedOccupationDetails.value;
  }

  const hasOccupationPayload =
    Object.prototype.hasOwnProperty.call(sanitized, "occupation") ||
    Object.prototype.hasOwnProperty.call(sanitized, "occupation_details");

  if (
    typeof sanitized.education_status === "string" &&
    sanitized.education_status.trim().toLowerCase() === "currently studying"
  ) {
    if (Object.prototype.hasOwnProperty.call(sanitized, "occupation")) {
      sanitized.occupation = null;
    }
    if (Object.prototype.hasOwnProperty.call(sanitized, "occupation_details")) {
      sanitized.occupation_details = null;
    }
  } else if (
    hasOccupationPayload &&
    isBlankOrNilOccupation(sanitized.occupation)
  ) {
    if (Object.prototype.hasOwnProperty.call(sanitized, "occupation_details")) {
      sanitized.occupation_details = null;
    }
  } else if (
    typeof sanitized.occupation === "string" &&
    sanitized.occupation.trim().toLowerCase() === "others" &&
    (typeof sanitized.occupation_details !== "string" ||
      sanitized.occupation_details.trim().length === 0)
  ) {
    return {
      ok: false,
      error: "Please specify occupation details when Occupation is Others",
    };
  }

  for (
    const textField of [
      "madrasa_education",
      "remarks",
    ] as const
  ) {
    if (Object.prototype.hasOwnProperty.call(input, textField)) {
      const parsed = parseOptionalTrimmedText(input[textField], textField);
      if (!parsed.ok) return parsed;
      sanitized[textField] = parsed.value;
    }
  }

  for (const boolField of HEALTH_BOOLEAN_FIELDS) {
    if (Object.prototype.hasOwnProperty.call(input, boolField)) {
      const parsed = parseOptionalTriStateBoolean(input[boolField], boolField);
      if (!parsed.ok) return parsed;
      sanitized[boolField] = parsed.value;
    }
  }

  for (const addField of ADDITIONAL_BOOLEAN_FIELDS) {
    if (Object.prototype.hasOwnProperty.call(input, addField)) {
      const parsed = parseOptionalTriStateBoolean(input[addField], addField);
      if (!parsed.ok) return parsed;
      sanitized[addField] = parsed.value;
    }
  }

  if (
    Object.prototype.hasOwnProperty.call(
      input,
      "other_health_condition_details",
    )
  ) {
    const parsedDetails = parseOptionalTrimmedText(
      input.other_health_condition_details,
      "other_health_condition_details",
    );
    if (!parsedDetails.ok) return parsedDetails;
    sanitized.other_health_condition_details = parsedDetails.value;
  }

  if (sanitized.has_other_health_condition === true) {
    if (
      typeof sanitized.other_health_condition_details !== "string" ||
      sanitized.other_health_condition_details.trim().length === 0
    ) {
      return {
        ok: false,
        error:
          "Please describe the other health condition when 'Other health condition' is Yes",
      };
    }
  } else {
    sanitized.other_health_condition_details = null;
  }

  if (Object.prototype.hasOwnProperty.call(input, "blood_group")) {
    const parsedBg = parseOptionalBloodGroup(input.blood_group);
    if (!parsedBg.ok) return parsedBg;
    sanitized.blood_group = parsedBg.value;
  }

  return { ok: true, payload: sanitized };
}

export function mapLegacyMemberInsertRpcError(
  actionLabel: string,
  houseId: string,
  requireHead: boolean,
  insertErr: RpcErrorLike,
  jsonErrFn: JsonErrFn,
): Response {
  const errCode = typeof insertErr.code === "string"
    ? insertErr.code.trim().toUpperCase()
    : "UNKNOWN";
  const rawMsg = typeof insertErr.message === "string"
    ? insertErr.message.trim()
    : "";
  const lower = rawMsg.toLowerCase();

  console.error(`${actionLabel} rpc error:`, {
    house_id: houseId,
    code: errCode,
  });

  if (errCode === "42501") {
    return jsonErrFn("Forbidden", 403);
  }
  if (errCode === "P0002") {
    return jsonErrFn(
      "Household or household details record was not found.",
      404,
    );
  }
  if (errCode === "40001" || errCode === "40P01") {
    return jsonErrFn(
      "Household changed concurrently. Reload and try again.",
      409,
      {},
      { conflict: errCode === "40001", retryable: true },
    );
  }
  if (errCode === "23505") {
    return jsonErrFn(
      "This household already has a Household Head record.",
      409,
      {},
      { conflict: true, code: DESIGNATION_ERROR_CODES.headExists },
    );
  }
  if (
    errCode === "22023" ||
    errCode === "22003" ||
    errCode === "22007" ||
    errCode === "22008" ||
    errCode === "23514" ||
    lower.includes("date of birth cannot be in the future") ||
    lower.includes("age must be a whole number from 0 to 130")
  ) {
    if (lower.includes('incomplete value "hea"')) {
      return jsonErrFn(
        'Relation cannot be incomplete value "hea". Enter a full family relationship instead.',
        400,
      );
    }
    if (lower.includes("date of birth cannot be in the future")) {
      return jsonErrFn("Date of birth cannot be in the future.", 400);
    }
    if (lower.includes("age must be a whole number from 0 to 130")) {
      return jsonErrFn("Age must be a whole number from 0 to 130.", 400);
    }
    if (
      errCode === "22023" &&
      (lower.includes("relation") ||
        lower.includes("full name") ||
        lower.includes("gender") ||
        lower.includes("marital_status") ||
        lower.includes("blood_group") ||
        lower.includes("other health condition"))
    ) {
      return jsonErrFn(rawMsg, 400);
    }
    return jsonErrFn(
      requireHead
        ? "Invalid Household Head member details."
        : "Invalid legacy family member details.",
      400,
    );
  }
  if (errCode === "P0004") {
    if (
      lower.includes("head_already_exists") ||
      lower.includes("already has a household head") ||
      lower.includes("already has a designated household head")
    ) {
      return jsonErrFn(
        "This household already has a Household Head record.",
        409,
        {},
        { conflict: true, code: DESIGNATION_ERROR_CODES.headExists },
      );
    }
    if (lower.includes('legacy incomplete head ("hea")')) {
      return jsonErrFn(
        'Another member in this household has an incomplete legacy "hea" relationship. Resolve or designate that member using Set as Household Head instead.',
        409,
        {},
        {
          conflict: true,
          code: DESIGNATION_ERROR_CODES.legacyHeadNeedsResolution,
        },
      );
    }
    if (lower.includes("strictly restricted to approved")) {
      return jsonErrFn(
        "Legacy member addition via staff is strictly restricted to approved households.",
        409,
        {},
        { conflict: true },
      );
    }
    if (lower.includes("expected_member_count is unset (null)")) {
      return jsonErrFn(
        "Legacy approved member addition is only allowed while expected_member_count is unset (NULL).",
        409,
        {},
        { conflict: true },
      );
    }
    return jsonErrFn(
      requireHead
        ? "Household Head cannot be added for this household."
        : "Family member cannot be added for this household.",
      409,
    );
  }
  return jsonErrFn(
    requireHead
      ? "Failed to add Household Head member"
      : "Failed to add legacy family member",
    500,
  );
}

export function mapStaffMemberDeleteRpcError(
  deleteErr: RpcErrorLike,
  jsonErrFn: JsonErrFn,
): Response {
  const errCode = typeof deleteErr.code === "string"
    ? deleteErr.code.trim().toUpperCase()
    : "UNKNOWN";
  const rawMsg = typeof deleteErr.message === "string"
    ? deleteErr.message.trim()
    : "";
  const lower = rawMsg.toLowerCase();

  console.error("delete_member rpc error:", { code: errCode });

  if (errCode === "42501") {
    return jsonErrFn("Forbidden", 403);
  }
  if (errCode === "P0002") {
    return jsonErrFn(
      "Member or household record was not found.",
      404,
      {},
      { conflict: true },
    );
  }
  if (errCode === "40001" || errCode === "40P01") {
    return jsonErrFn(
      "Member changed concurrently. Reload and try again.",
      409,
      {},
      { conflict: errCode === "40001", retryable: true },
    );
  }
  if (errCode === "22023") {
    return jsonErrFn("Invalid member deletion request.", 400);
  }
  if (errCode === "P0004") {
    if (lower.includes("retain at least one")) {
      return jsonErrFn(
        "A submitted or approved household must retain at least one non-head family member when deleting non-head members.",
        409,
        {},
        { conflict: true },
      );
    }
    if (lower.includes("current household status")) {
      return jsonErrFn(
        "Members cannot be deleted in the current household status.",
        409,
        {},
        { conflict: true },
      );
    }
    return jsonErrFn(
      "This member cannot be deleted in the current household state.",
      409,
      {},
      { conflict: true },
    );
  }
  return jsonErrFn("Failed to delete household member", 500);
}

export function mapHeadTransferRpcError(
  rpcErr: RpcErrorLike,
  jsonErr: JsonErrFn,
): Response {
  const sqlState =
    typeof rpcErr.code === "string" ? rpcErr.code.trim().toUpperCase() : "";
  const message =
    typeof rpcErr.message === "string" ? rpcErr.message.trim() : "";

  console.error("staff transfer household head RPC error:", sqlState || "UNKNOWN");

  if (sqlState === "42501") {
    return jsonErr(
      "Forbidden: only active Admin or Committee staff can transfer Household Head.",
      403,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.unauthorized },
    );
  }

  if (sqlState === "40001") {
    return jsonErr(
      "Household or member records changed elsewhere. Reload the household and try again.",
      409,
      {},
      {
        conflict: true,
        retryable: false,
        code: HEAD_TRANSFER_ERROR_CODES.staleVersion,
      },
    );
  }

  if (sqlState === "40P01") {
    return jsonErr(
      "Temporary database contention occurred while transferring Household Head. Please try again.",
      409,
      {},
      {
        retryable: true,
        code: HEAD_TRANSFER_ERROR_CODES.temporaryContention,
      },
    );
  }

  if (sqlState === "P0002") {
    const lower = message.toLowerCase();
    if (lower.includes("successor")) {
      return jsonErr(
        "Selected successor member was not found in this household.",
        404,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.targetNotFound },
      );
    }
    if (lower.includes("details")) {
      return jsonErr(
        "Household details record was not found for Head transfer.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.targetNotFound },
      );
    }
    return jsonErr(
      "Household was not found.",
      404,
      {},
      { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.targetNotFound },
    );
  }

  if (sqlState === "23505") {
    return jsonErr(
      "Multiple Household Head records exist for this household. Resolve Head uniqueness before transferring.",
      409,
      {},
      {
        conflict: true,
        code: HEAD_TRANSFER_ERROR_CODES.uniquenessConflict,
      },
    );
  }

  if (sqlState === "P0004") {
    const lower = message.toLowerCase();
    if (isWardConflictMessage(lower)) {
      return jsonErr(
        "Stored household ward conflicts with the official house assignment. Reconcile household ward before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.wardConflict },
      );
    }
    if (isLocalityConflictMessage(lower)) {
      return jsonErr(
        "Stored household locality conflicts with the official house assignment. Reconcile household locality before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.localityConflict },
      );
    }
    if (
      lower.includes("date of birth") ||
      lower.includes("invalid age") ||
      lower.includes("age must be")
    ) {
      return jsonErr(
        "The current Household Head or selected successor has an invalid age or date of birth. Update that member record before transferring Household Head.",
        409,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidMemberAgeOrDob },
      );
    }
    if (lower.includes("status and approval") || lower.includes("inconsistent")) {
      return jsonErr(
        "Household status and approval state are inconsistent. Reconcile household status before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.statusInconsistency },
      );
    }
    if (lower.includes("exactly one household details")) {
      return jsonErr(
        "Multiple household details records exist for this household. Resolve duplicate records before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.multipleDetailsRecords },
      );
    }
    if (lower.includes("gender")) {
      return jsonErr(
        "Selected successor must have a valid gender (Male, Female, or Other) before becoming Household Head.",
        409,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidSuccessorGender },
      );
    }
    if (lower.includes("full name")) {
      return jsonErr(
        "Selected successor must have a full name before becoming Household Head.",
        409,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidSuccessorName },
      );
    }
    if (
      lower.includes("ambiguous") ||
      lower.includes("multiple members have") ||
      lower.includes('has both a household head and unresolved incomplete legacy "hea"')
    ) {
      return jsonErr(
        lower.includes("has both a household head")
          ? "This household has both a Household Head and unresolved legacy 'hea' member relationship(s). Update or remove the 'hea' member records before transferring Household Head."
          : "Multiple members have incomplete legacy 'hea' relationships. Update those members' relationships before setting the Household Head.",
        409,
        {},
        {
          conflict: true,
          code: HEAD_TRANSFER_ERROR_CODES.ambiguousLegacyHead,
        },
      );
    }
    if (lower.includes('legacy incomplete head ("hea")')) {
      return jsonErr(
        "An existing member has an incomplete 'hea' relationship. Specify their new family relationship or set that member directly as Household Head.",
        409,
        {},
        {
          conflict: true,
          code: HEAD_TRANSFER_ERROR_CODES.legacyHeadNeedsResolution,
        },
      );
    }
    if (lower.includes("no current household head")) {
      return jsonErr(
        "No current Household Head record exists for this household.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.noCurrentHead },
      );
    }
    if (lower.includes("current household status")) {
      return jsonErr(
        "Household Head transfer is only allowed for Incomplete, Pending review, or Approved households.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.ineligibleStatus },
      );
    }
    return jsonErr(
      "Household Head transfer could not be completed in the current household state.",
      409,
      {},
      { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.preconditionFailed },
    );
  }

  if (sqlState === "23514") {
    return jsonErr(
      "Household Head transfer could not satisfy household completeness rules. Verify member and household details and try again.",
      409,
      {},
      {
        conflict: true,
        code: HEAD_TRANSFER_ERROR_CODES.completenessInvariantFailed,
      },
    );
  }

  if (sqlState === "P0001") {
    const lower = message.toLowerCase();
    if (isWardConflictMessage(lower)) {
      return jsonErr(
        "Stored household ward conflicts with the official house assignment. Reconcile household ward before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.wardConflict },
      );
    }
    if (isLocalityConflictMessage(lower)) {
      return jsonErr(
        "Stored household locality conflicts with the official house assignment. Reconcile household locality before transferring Household Head.",
        409,
        {},
        { conflict: true, code: HEAD_TRANSFER_ERROR_CODES.localityConflict },
      );
    }
    if (lower.includes("date of birth") || lower.includes("age must be")) {
      return jsonErr(
        "The current Household Head or selected successor has an invalid age or date of birth. Update that member record before transferring Household Head.",
        409,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidMemberAgeOrDob },
      );
    }
  }

  if (sqlState === "22023") {
    const lower = message.toLowerCase();
    if (lower.includes("provided together or omitted together")) {
      return jsonErr(
        "Previous Household Head ID, relationship, and row version must all be provided together when transferring from an existing Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("already the current household head")) {
      return jsonErr(
        "The selected member is already the current Household Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("different member")) {
      return jsonErr(
        "The new Household Head must be a different member from the current Household Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("relationship cannot be head")) {
      return jsonErr(
        "Previous Household Head relationship cannot be Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes('incomplete value "hea"')) {
      return jsonErr(
        'Previous Household Head relationship cannot be incomplete value "hea".',
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("relationship is required")) {
      return jsonErr(
        "A new family relationship is required for the previous Household Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("exceed 80")) {
      return jsonErr(
        "Previous Household Head relationship must not exceed 80 characters.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (lower.includes("transfer reason")) {
      return jsonErr(
        "Transfer reason must not exceed 300 characters.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    return jsonErr(
      "Invalid Household Head transfer request parameters.",
      400,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
    );
  }

  return jsonErr(
    "Failed to transfer Household Head. Please try again.",
    500,
    {},
    { code: HEAD_TRANSFER_ERROR_CODES.transferFailed },
  );
}

export async function handleTransferHouseholdHeadAction(
  adminClient: Pick<AdminClientForHeadTransfer, "rpc">,
  caller: StaffCallerRow,
  callerUser: StaffAuthUserLike,
  body: Record<string, unknown>,
  { jsonOk, jsonErr }: { jsonOk: JsonOkFn; jsonErr: JsonErrFn },
): Promise<Response> {
  const isAdmin = caller.role === "admin";
  if (
    !caller.is_active ||
    !callerUser?.id ||
    (!isAdmin && caller.role !== "committee")
  ) {
    return jsonErr(
      "Forbidden: only active Admin or Committee staff can transfer Household Head.",
      403,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.unauthorized },
    );
  }

  for (const key of Object.keys(body)) {
    if (!ALLOWED_TRANSFER_BODY_KEYS.has(key)) {
      return jsonErr(
        `Protected or unexpected parameter '${key}' is not allowed`,
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
  }

  const houseId =
    typeof body.house_id === "string" ? body.house_id.trim() : "";
  if (!isCanonicalUuid(houseId)) {
    return jsonErr(
      "'house_id' must be a valid household UUID",
      400,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
    );
  }

  const newHeadMemberId =
    typeof body.new_head_member_id === "string"
      ? body.new_head_member_id.trim()
      : "";
  if (!isCanonicalUuid(newHeadMemberId)) {
    return jsonErr(
      "'new_head_member_id' must be a valid member UUID",
      400,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
    );
  }

  const rawPrevHeadId = body.previous_head_member_id;
  const rawPrevRel = body.previous_head_new_relation;
  const rawPrevVersion = body.expected_previous_head_row_version;

  const hasAnyPrevInput =
    (rawPrevHeadId !== undefined && rawPrevHeadId !== null && String(rawPrevHeadId).trim() !== "") ||
    (rawPrevRel !== undefined && rawPrevRel !== null && String(rawPrevRel).trim() !== "") ||
    (rawPrevVersion !== undefined && rawPrevVersion !== null);

  let previousHeadMemberId: string | null = null;
  let previousHeadNewRelation: string | null = null;
  let prevHeadRowVersion: number | null = null;

  if (hasAnyPrevInput) {
    const hasPrevId =
      typeof rawPrevHeadId === "string" && rawPrevHeadId.trim().length > 0;
    const hasPrevRel =
      typeof rawPrevRel === "string" && rawPrevRel.trim().length > 0;
    const hasPrevVer =
      rawPrevVersion !== undefined && rawPrevVersion !== null;

    if (!hasPrevId || !hasPrevRel || !hasPrevVer) {
      return jsonErr(
        "Previous Household Head ID, new relationship, and row version must all be provided together when replacing an existing Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }

    const trimmedPrevHeadId = (rawPrevHeadId as string).trim();
    if (!isCanonicalUuid(trimmedPrevHeadId)) {
      return jsonErr(
        "'previous_head_member_id' must be a valid member UUID",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }

    if (trimmedPrevHeadId.toLowerCase() === newHeadMemberId.toLowerCase()) {
      return jsonErr(
        "The new Household Head must be a different member from the current Household Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }

    const trimmedPrevRel = (rawPrevRel as string).trim();
    if (trimmedPrevRel.length > 80) {
      return jsonErr(
        "Previous Household Head relationship must not exceed 80 characters.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (trimmedPrevRel.toLowerCase() === "head") {
      return jsonErr(
        "Previous Household Head relationship cannot be Head.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    if (trimmedPrevRel.toLowerCase() === "hea") {
      return jsonErr(
        'Previous Household Head relationship cannot be incomplete value "hea".',
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }

    const parsedPrevVersion = parseRequiredPositiveRowVersion(
      rawPrevVersion,
      "expected_previous_head_row_version",
    );
    if (!parsedPrevVersion.ok) {
      return jsonErr(
        parsedPrevVersion.error,
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }

    previousHeadMemberId = trimmedPrevHeadId;
    previousHeadNewRelation = trimmedPrevRel;
    prevHeadRowVersion = parsedPrevVersion.value;
  }

  const nextVersion = parseRequiredPositiveRowVersion(
    body.expected_new_head_row_version,
    "expected_new_head_row_version",
  );
  if (!nextVersion.ok) {
    return jsonErr(
      nextVersion.error,
      400,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
    );
  }

  const detailsVersion = parseOptionalPositiveRowVersion(
    body.expected_details_row_version,
    "expected_details_row_version",
  );
  if (!detailsVersion.ok) {
    return jsonErr(
      detailsVersion.error,
      400,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
    );
  }

  let transferReason: string | null = null;
  if (
    body.transfer_reason !== undefined &&
    body.transfer_reason !== null
  ) {
    if (typeof body.transfer_reason !== "string") {
      return jsonErr(
        "'transfer_reason' must be a string or null",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    const trimmedReason = body.transfer_reason.trim();
    if (trimmedReason.length > 300) {
      return jsonErr(
        "Transfer reason must not exceed 300 characters.",
        400,
        {},
        { code: HEAD_TRANSFER_ERROR_CODES.invalidRequest },
      );
    }
    transferReason = trimmedReason.length > 0 ? trimmedReason : null;
  }

  let transferResult: unknown;
  let transferErr: RpcErrorLike | null = null;
  try {
    const rpcResponse = await adminClient.rpc("staff_transfer_household_head", {
      p_staff_user_id: callerUser.id,
      p_house_id: houseId,
      p_previous_head_member_id: previousHeadMemberId,
      p_new_head_member_id: newHeadMemberId,
      p_previous_head_new_relation: previousHeadNewRelation,
      p_expected_previous_head_row_version: prevHeadRowVersion,
      p_expected_new_head_row_version: nextVersion.value,
      p_expected_details_row_version: detailsVersion.value,
      p_transfer_reason: transferReason,
    });
    transferResult = rpcResponse.data;
    transferErr = rpcResponse.error;
  } catch {
    console.error("staff_transfer_household_head threw transport exception");
    return jsonErr(
      "Failed to transfer Household Head. Please try again.",
      500,
      {},
      { code: HEAD_TRANSFER_ERROR_CODES.transferFailed },
    );
  }

  if (transferErr) {
    return mapHeadTransferRpcError(transferErr, jsonErr);
  }

  const payload =
    transferResult &&
    typeof transferResult === "object" &&
    !Array.isArray(transferResult)
      ? (transferResult as Record<string, unknown>)
      : {};

  return jsonOk({
    success: true,
    operation_type: payload.operation_type ?? null,
    audit_id: payload.audit_id ?? null,
    previous_head: payload.previous_head ?? null,
    new_head: payload.new_head ?? null,
    details: payload.details ?? null,
    household: payload.household ?? null,
    household_status: payload.household_status ?? null,
    previous_status: payload.previous_status ?? null,
    is_approved: payload.is_approved ?? null,
    transitioned_to_pending: payload.transitioned_to_pending ?? false,
    completeness: payload.completeness ?? null,
  });
}
