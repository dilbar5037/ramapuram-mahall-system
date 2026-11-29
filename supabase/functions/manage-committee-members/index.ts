// manage-committee-members/index.ts
// Supabase Edge Function — Committee Member / Admin management
//
// All actions require a valid Supabase Auth Bearer token (staff/admin only).
// The service-role key is read from a secret env var and NEVER exposed to the Flutter client or any frontend code.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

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

const MEMBER_SELECT_COLUMNS =
  "id, house_id, full_name, gender, age, relation, marital_status, education, occupation, madrasa_education, disease, is_bedridden, has_cancer, has_kidney_disease, has_serious_illness, has_disability_over_40_percent, has_other_health_condition, other_health_condition_details, is_orphan_under_18, blood_group, interested_in_blood_donation, remarks, date_of_birth";

const HEALTH_BOOLEAN_FIELDS = [
  "is_bedridden",
  "has_cancer",
  "has_kidney_disease",
  "has_serious_illness",
  "has_disability_over_40_percent",
  "has_other_health_condition",
] as const;

const ADDITIONAL_BOOLEAN_FIELDS = [
  "is_orphan_under_18",
  "interested_in_blood_donation",
] as const;

const ALLOWED_BLOOD_GROUPS = [
  "A+",
  "A-",
  "B+",
  "B-",
  "AB+",
  "AB-",
  "O+",
  "O-",
] as const;

function parseOptionalTriStateBoolean(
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

function parseOptionalBloodGroup(
  value: unknown,
): { ok: true; value: string | null } | { ok: false; error: string } {
  if (value === undefined || value === null) {
    return { ok: true, value: null };
  }
  if (typeof value !== "string") {
    return { ok: false, error: "'blood_group' must be a valid blood group or null" };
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
    error: "'blood_group' must be one of A+, A-, B+, B-, AB+, AB-, O+, O- or null",
  };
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
    { name: "is_committee_managed", type: "boolean" },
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
    { name: "ration_card_no", type: "text" },
    { name: "house_type", type: "text" },
    { name: "ration_card_type", type: "text" },
    { name: "created_at", type: "timestamptz" },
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
    { name: "has_serious_illness", type: "boolean" },
    { name: "has_disability_over_40_percent", type: "boolean" },
    { name: "has_other_health_condition", type: "boolean" },
    { name: "other_health_condition_details", type: "text" },
    { name: "is_orphan_under_18", type: "boolean" },
    { name: "blood_group", type: "text" },
    { name: "interested_in_blood_donation", type: "boolean" },
    { name: "remarks", type: "text" },
    { name: "created_at", type: "timestamp" },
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

  // All actions require a valid authenticated user JWT.
  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) {
    return jsonErr("Missing or malformed Authorization header", 401);
  }
  const callerJwt = authHeader.slice(7);

  // Resolve caller identity by passing the JWT explicitly.
  const {
    data: { user: callerUser },
    error: userErr,
  } = await adminClient.auth.getUser(callerJwt);

  if (userErr || !callerUser) {
    return jsonErr("Unauthorized", 401);
  }

  // 4. Resolve caller's committee_members row
  const { data: caller, error: callerErr } = await adminClient
    .from("committee_members")
    .select("id, name, phone_number, role, is_active, user_id")
    .eq("user_id", callerUser.id)
    .maybeSingle<CMRow>();

  if (callerErr) {
    console.error("caller lookup:", callerErr.message);
    return jsonErr("Server error during authorization", 500);
  }
  if (!caller) return jsonErr("Forbidden: not a committee member", 403);
  if (!caller.is_active) {
    return jsonErr("Forbidden: account is deactivated", 403);
  }
  if (caller.role !== "admin" && caller.role !== "committee") {
    return jsonErr("Forbidden: invalid staff role", 403);
  }

  const isAdmin = caller.role === "admin";

  const syncGlobalAndHouseholdPhone = async (
    userId: string,
    newPhone: string,
  ): Promise<{ success: true } | { success: false; response: Response }> => {
    const { error: phoneIdentErr } = await adminClient
      .from("user_phone_identities")
      .upsert(
        {
          user_id: userId,
          phone_number: newPhone,
          updated_at: new Date().toISOString(),
        },
        { onConflict: "user_id" },
      );
    if (phoneIdentErr) {
      console.error(
        "phone sync user_phone_identities, code:",
        phoneIdentErr.code,
      );
      return {
        success: false,
        response: jsonErr(
          "Phone update was applied to staff records, but global phone identity synchronization failed. The update remains pending for recovery.",
          503,
        ),
      };
    }

    const { data: householdMap, error: hhErr } = await adminClient
      .from("household_users")
      .select("house_id")
      .eq("user_id", userId)
      .maybeSingle();

    if (hhErr) {
      console.error("phone sync household_users, code:", hhErr.code);
      return {
        success: false,
        response: jsonErr(
          "Phone update was applied to staff records, but household identity verification failed. The update remains pending for recovery.",
          503,
        ),
      };
    }

    if (householdMap?.house_id) {
      const { data: updatedHouse, error: housePhoneErr } = await adminClient
        .from("houses")
        .update({ phone_number: newPhone })
        .eq("id", householdMap.house_id)
        .select("id")
        .maybeSingle();

      if (housePhoneErr) {
        console.error(
          "phone sync houses phone_number, code:",
          housePhoneErr.code,
        );
        return {
          success: false,
          response: jsonErr(
            "Phone update was applied to staff records, but household phone synchronization failed. The update remains pending for recovery.",
            503,
          ),
        };
      }

      if (!updatedHouse) {
        console.error(
          "phone sync houses phone_number: targeted house row was not updated",
        );
        return {
          success: false,
          response: jsonErr(
            "Phone update was applied to staff records, but the associated household record could not be updated. The update remains pending for recovery.",
            503,
          ),
        };
      }
    }

    return { success: true };
  };

  const finishPhoneOperation = async (
    operation: PhoneSyncOperation,
  ): Promise<
    | { member: CMRow; nameConflict: boolean }
    | { response: Response }
  > => {
    const expectedEmail =
      `${operation.expected_phone}@staff.ramapuram-mahall.local`;
    const desiredEmail =
      `${operation.desired_phone}@staff.ramapuram-mahall.local`;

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

    if (
      authResult.user.email !== expectedEmail &&
      authResult.user.email !== desiredEmail
    ) {
      return {
        response: jsonErr(
          "Phone update is pending because the Auth email differs from both the expected and requested identity. Manual review is required.",
          409,
        ),
      };
    }

    if (authResult.user.email === expectedEmail) {
      const { error: authUpdateErr } =
        await adminClient.auth.admin.updateUserById(operation.user_id, {
          email: desiredEmail,
          user_metadata: { phone_number: operation.desired_phone },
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
        if (verifyResult.user.email !== desiredEmail) {
          if (
            verifyResult.user.email === expectedEmail &&
            authUpdateErr.status >= 400 &&
            authUpdateErr.status < 500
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
    if (syncedAuthResult.user.email !== desiredEmail) {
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
      const { error: metadataErr } =
        await adminClient.auth.admin.updateUserById(operation.user_id, {
          user_metadata: { phone_number: operation.desired_phone },
        });
      if (metadataErr) {
        console.error(
          "phone sync metadata, status:",
          metadataErr.status ?? "unknown",
        );
        const { data: verifyMetadataResult, error: verifyMetadataErr } =
          await adminClient.auth.admin.getUserById(operation.user_id);
        if (
          verifyMetadataErr ||
          !verifyMetadataResult.user ||
          verifyMetadataResult.user.email !== desiredEmail ||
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

    const memberSelection =
      "id, name, phone_number, role, is_active, created_at, user_id";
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
      .eq("phone_number", operation.expected_phone);
    if (operation.name_requested) {
      dbUpdate = dbUpdate.eq("name", operation.expected_name);
    }
    const { data: updatedMember, error: dbUpdateErr } = await dbUpdate
      .select(memberSelection)
      .maybeSingle<CMRow>();
    if (updatedMember) {
      const syncResult = await syncGlobalAndHouseholdPhone(
        operation.user_id,
        operation.desired_phone,
      );
      if (!syncResult.success) {
        return { response: syncResult.response };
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
      return { member: updatedMember, nameConflict: false };
    }

    if (dbUpdateErr) {
      console.error("phone sync database update, code:", dbUpdateErr.code);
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
          .eq("phone_number", operation.expected_phone)
          .select(memberSelection)
          .maybeSingle<CMRow>();
      if (phoneOnlyMember) {
        currentMember.phone_number = phoneOnlyMember.phone_number;
        currentMember.name = phoneOnlyMember.name;
        nameConflict = true;
        const syncResult = await syncGlobalAndHouseholdPhone(
          operation.user_id,
          operation.desired_phone,
        );
        if (!syncResult.success) {
          return { response: syncResult.response };
        }
      } else {
        if (phoneOnlyErr) {
          console.error(
            "phone sync conditional update, code:",
            phoneOnlyErr.code,
          );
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
    } else if (currentMember.phone_number !== operation.desired_phone) {
      return {
        response: jsonErr(
          "Phone update is pending because the database phone changed concurrently. Manual review is required.",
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
    return { member: currentMember, nameConflict };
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

    const { error: delAuthErr } = await adminClient.auth.admin.deleteUser(
      claimResult.auth_user_id,
    );

    let isPurged = false;
    let safeAuthErrorCode: string | null = null;

    if (!delAuthErr) {
      isPurged = true;
    } else {
      const authErrorCode =
        typeof (delAuthErr as any)?.code === "string"
          ? (delAuthErr as any).code.toLowerCase().trim()
          : "";

      // Reliable structured evidence: HTTP 404 from Supabase Auth with code 'user_not_found'
      if (delAuthErr.status === 404 && authErrorCode === "user_not_found") {
        isPurged = true;
      } else {
        safeAuthErrorCode =
          authErrorCode ||
          (delAuthErr.status ? `auth_${delAuthErr.status}` : "auth_error");
      }
    }

    if (isPurged) {
      const { data: updatedJob, error: updateCompleteErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "completed",
          error_message: null,
          updated_at: new Date().toISOString(),
        })
        .eq("id", claimResult.job_id)
        .eq("attempts", claimResult.attempts)
        .eq("status", "processing")
        .select("id")
        .maybeSingle();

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

      if (!updatedJob) {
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
    } else {
      const { data: updatedJob, error: updateFailedErr } = await adminClient
        .from("pending_auth_cleanups")
        .update({
          status: "failed",
          error_message: safeAuthErrorCode,
          updated_at: new Date().toISOString(),
        })
        .eq("id", claimResult.job_id)
        .eq("attempts", claimResult.attempts)
        .eq("status", "processing")
        .select("id")
        .maybeSingle();

      if (updateFailedErr) {
        console.error(
          "cleanup status update failed, code:",
          updateFailedErr.code,
        );
      } else if (!updatedJob) {
        console.error(
          "cleanup status update: failed claim lease expired or superseded",
        );
      }

      return jsonErr(
        "Committee account removed, but Auth cleanup failed. Please retry cleanup.",
        502,
      );
    }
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
        { count: committeeManagedHouseholds, error: committeeManagedErr },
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
        adminClient
          .from("houses")
          .select("id", { count: "exact", head: true })
          .eq("is_committee_managed", true),
      ]);
      const summaryErrors = [
        activeHouseholdsErr,
        pendingHouseholdsErr,
        approvedHouseholdsErr,
        totalMembersErr,
        totalOfficialHousesErr,
        unclaimedHousesErr,
        committeeManagedErr,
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
        committee_managed_households: committeeManagedHouseholds ?? 0,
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
        console.error("staff remove household:", removeErr.message);
        if (removeErr.code === "P0002") {
          return jsonErr("Household not found", 404);
        }
        return jsonErr("Failed to remove household", 500);
      }

      if (releaseResult?.should_delete_auth_user && releaseResult?.auth_user_id) {
        const { error: delAuthErr } = await adminClient.auth.admin.deleteUser(
          releaseResult.auth_user_id,
        );
        if (delAuthErr) {
          console.error(
            `staff remove household: failed to delete Auth user ${releaseResult.auth_user_id}:`,
            delAuthErr.message,
          );
          await adminClient
            .from("pending_auth_cleanups")
            .update({
              status: "failed",
              error_message: delAuthErr.message,
              attempts: 1,
              last_attempt_at: new Date().toISOString(),
            })
            .eq("auth_user_id", releaseResult.auth_user_id)
            .eq("status", "pending");

          return jsonErr(
            "Household claim released, but Auth account cleanup is pending reconciliation.",
            502,
          );
        } else {
          await adminClient
            .from("pending_auth_cleanups")
            .update({
              status: "completed",
              updated_at: new Date().toISOString(),
            })
            .eq("auth_user_id", releaseResult.auth_user_id);
        }
      } else {
        // Safe retry check: If should_delete_auth_user is false (e.g. household already released),
        // check if there is an uncompleted pending cleanup for this house
        const { data: pendingCleanup } = await adminClient
          .from("pending_auth_cleanups")
          .select("id, auth_user_id, attempts")
          .eq("house_id", houseId)
          .neq("status", "completed")
          .order("created_at", { ascending: false })
          .limit(1)
          .maybeSingle();

        if (pendingCleanup) {
          const { error: retryAuthErr } = await adminClient.auth.admin.deleteUser(
            pendingCleanup.auth_user_id,
          );
          if (retryAuthErr && retryAuthErr.message?.toLowerCase().includes("not found")) {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "completed",
                updated_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);
          } else if (retryAuthErr) {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "failed",
                error_message: retryAuthErr.message,
                attempts: (pendingCleanup.attempts || 0) + 1,
                last_attempt_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);

            return jsonErr(
              "Household claim released, but Auth account cleanup is pending reconciliation.",
              502,
            );
          } else {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "completed",
                updated_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);
          }
        }
      }

      return jsonOk({
        message: "Household claim released successfully",
        house_id: houseId,
        auth_cleanup_status: "completed",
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
        console.error("staff archive house:", archiveErr.message);
        if (archiveErr.code === "P0002") {
          return jsonErr("Household not found", 404);
        }
        return jsonErr("Failed to archive household", 500);
      }

      const releaseDetails = archiveResult?.release_details;
      if (releaseDetails?.should_delete_auth_user && releaseDetails?.auth_user_id) {
        const { error: delAuthErr } = await adminClient.auth.admin.deleteUser(
          releaseDetails.auth_user_id,
        );
        if (delAuthErr) {
          console.error(
            `staff archive house: failed to delete Auth user ${releaseDetails.auth_user_id}:`,
            delAuthErr.message,
          );
          await adminClient
            .from("pending_auth_cleanups")
            .update({
              status: "failed",
              error_message: delAuthErr.message,
              attempts: 1,
              last_attempt_at: new Date().toISOString(),
            })
            .eq("auth_user_id", releaseDetails.auth_user_id)
            .eq("status", "pending");

          return jsonErr(
            "Household archived, but Auth account cleanup is pending reconciliation.",
            502,
          );
        } else {
          await adminClient
            .from("pending_auth_cleanups")
            .update({
              status: "completed",
              updated_at: new Date().toISOString(),
            })
            .eq("auth_user_id", releaseDetails.auth_user_id);
        }
      } else {
        // Retry check for pending cleanups
        const { data: pendingCleanup } = await adminClient
          .from("pending_auth_cleanups")
          .select("id, auth_user_id, attempts")
          .eq("house_id", houseId)
          .neq("status", "completed")
          .order("created_at", { ascending: false })
          .limit(1)
          .maybeSingle();

        if (pendingCleanup) {
          const { error: retryAuthErr } = await adminClient.auth.admin.deleteUser(
            pendingCleanup.auth_user_id,
          );
          if (retryAuthErr && retryAuthErr.message?.toLowerCase().includes("not found")) {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "completed",
                updated_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);
          } else if (retryAuthErr) {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "failed",
                error_message: retryAuthErr.message,
                attempts: (pendingCleanup.attempts || 0) + 1,
                last_attempt_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);

            return jsonErr(
              "Household archived, but Auth account cleanup is pending reconciliation.",
              502,
            );
          } else {
            await adminClient
              .from("pending_auth_cleanups")
              .update({
                status: "completed",
                updated_at: new Date().toISOString(),
              })
              .eq("id", pendingCleanup.id);
          }
        }
      }

      return jsonOk({
        message: "Household archived successfully",
        house_id: houseId,
        auth_cleanup_status: "completed",
      });
    }

    case "approve_household": {
      if (!isAdmin && caller.role !== "committee") {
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

      const { data: household, error: householdErr } = await adminClient
        .from("houses")
        .select("id, status, is_approved")
        .eq("id", houseId)
        .maybeSingle();
      if (householdErr) {
        console.error("staff approve household lookup:", householdErr.code);
        return jsonErr("Failed to verify household", 500);
      }
      if (!household) return jsonErr("Household not found", 404);
      if (
        household.status !== "pending" ||
        household.is_approved !== false
      ) {
        return jsonErr("Household must be submitted for approval before it can be approved", 409);
      }

      const { data: approvedHousehold, error: approveErr } = await adminClient
        .from("houses")
        .update({ is_approved: true, status: "approved" })
        .eq("id", houseId)
        .eq("status", "pending")
        .eq("is_approved", false)
        .select("id, status, is_approved")
        .maybeSingle();
      if (approveErr) {
        console.error("staff approve household update:", approveErr.code);
        return jsonErr("Failed to approve household", 500);
      }
      if (!approvedHousehold) {
        return jsonErr(
          "Household status changed before approval could be completed",
          409,
        );
      }
      return jsonOk({ household: approvedHousehold });
    }

    case "submit_household": {
      if (!isAdmin && caller.role !== "committee") {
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

      const { data: household, error: householdErr } = await adminClient
        .from("houses")
        .select("id, status, is_approved")
        .eq("id", houseId)
        .maybeSingle();
      if (householdErr) {
        console.error("staff submit household lookup:", householdErr.code);
        return jsonErr("Failed to verify household", 500);
      }
      if (!household) return jsonErr("Household not found", 404);
      if (household.status !== "draft" || household.is_approved !== false) {
        return jsonErr("Only unapproved draft households can be submitted", 409);
      }

      const [{ data: details, error: detailsErr }, { count: memberCount, error: membersErr }] =
        await Promise.all([
          adminClient
            .from("house_details")
            .select("head_name, house_name, phone_number")
            .eq("house_id", houseId)
            .limit(1)
            .maybeSingle(),
          adminClient
            .from("members")
            .select("id", { count: "exact", head: true })
            .eq("house_id", houseId),
        ]);
      if (detailsErr || membersErr) {
        console.error(
          "staff submit household readiness check:",
          detailsErr?.message ?? membersErr?.message,
        );
        return jsonErr("Failed to verify household readiness", 500);
      }
      if (
        !details?.head_name?.trim() ||
        !details.house_name?.trim() ||
        !details.phone_number?.trim()
      ) {
        return jsonErr(
          "Complete the head name, house name, and contact phone before submitting",
          400,
        );
      }
      if (!memberCount) {
        return jsonErr(
          "Add at least one family member before submitting for approval",
          400,
        );
      }

      const { data: submittedHousehold, error: submitErr } = await adminClient
        .from("houses")
        .update({ status: "pending" })
        .eq("id", houseId)
        .eq("status", "draft")
        .eq("is_approved", false)
        .select("id, status, is_approved")
        .maybeSingle();
      if (submitErr) {
        console.error("staff submit household update:", submitErr.code);
        return jsonErr("Failed to submit household for approval", 500);
      }
      if (!submittedHousehold) {
        return jsonErr(
          "Household status changed before it could be submitted",
          409,
        );
      }
      return jsonOk({ household: submittedHousehold });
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
      if (!["all", "active", "pending", "approved", "unclaimed", "committee_managed", "draft"].includes(statusFilter)) {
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
        .select("id, mahall_house_number, status, is_approved, is_committee_managed, claimed_at, mahall_ward_number, locality", {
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
      } else if (statusFilter === "committee_managed") {
        householdQuery = householdQuery.eq("is_committee_managed", true);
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
              "id, house_id, mahall_house_number, head_name, father_name, father_alive, house_name, mahall_ward_number, locality, phone_number, whatsapp_number, ration_card_no, house_type, ration_card_type",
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

      const [{ data: house, error: houseErr }, { data: details, error: detailsErr }, { data: members, error: membersErr }] =
        await Promise.all([
          adminClient
            .from("houses")
            .select("id, mahall_house_number, status, is_approved")
            .eq("id", houseId)
            .maybeSingle(),
          adminClient
            .from("house_details")
            .select(
              "id, house_id, mahall_house_number, head_name, father_name, father_alive, house_name, mahall_ward_number, locality, phone_number, whatsapp_number, ration_card_no, house_type, ration_card_type",
            )
            .eq("house_id", houseId)
            .limit(1)
            .maybeSingle(),
          adminClient
            .from("members")
            .select(MEMBER_SELECT_COLUMNS)
            .eq("house_id", houseId)
            .order("created_at", { ascending: true }),
        ]);
      if (houseErr || detailsErr || membersErr) {
        console.error(
          "staff get household:",
          houseErr?.message ?? detailsErr?.message ?? membersErr?.message,
        );
        return jsonErr("Failed to retrieve household details", 500);
      }
      if (!house) return jsonErr("Household not found", 404);
      return jsonOk({ household: house, details, members: members ?? [] });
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

    case "create_household": {
      const houseNumber =
        typeof body.mahall_house_number === "string"
          ? body.mahall_house_number.trim()
          : "";
      const houseName =
        typeof body.house_name === "string" ? body.house_name.trim() : "";
      const headName =
        typeof body.head_name === "string" ? body.head_name.trim() : "";
      const rawContactPhone =
        typeof body.contact_phone === "string"
          ? body.contact_phone.trim()
          : typeof body.phone_number === "string"
          ? body.phone_number.trim()
          : "";
      const rawLoginPhone =
        typeof body.phone_number === "string" ? body.phone_number.trim() : "";
      const password =
        typeof body.password === "string" ? body.password : "";
      const confirmPassword =
        typeof body.confirm_password === "string" ? body.confirm_password : "";
      const committeeManaged = body.registration_mode === "committee_managed";
      const wardNumber =
        typeof body.mahall_ward_number === "string" ? body.mahall_ward_number.trim() : null;
      const locality =
        typeof body.locality === "string" ? body.locality.trim() : null;

      if (!houseNumber) return jsonErr("'mahall_house_number' is required", 400);
      if (!houseName) return jsonErr("'house_name' is required", 400);
      if (!headName) return jsonErr("'head_name' is required", 400);

      const contactPhone = normalisePhone(rawContactPhone);
      if (!contactPhone || !/^[6-9]\d{9}$/.test(contactPhone)) {
        return jsonErr(
          "Invalid household contact phone. Provide a valid 10-digit Indian mobile number.",
          400,
        );
      }

      const canonicalHouseNumber = houseNumber.toUpperCase();
      const { data: existingHouse, error: lookupErr } = await adminClient
        .from("houses")
        .select("id, status, is_approved, is_committee_managed, phone_number, claimed_at, mahall_ward_number, locality")
        .eq("mahall_house_number", canonicalHouseNumber)
        .maybeSingle();

      if (lookupErr) {
        console.error("staff create household lookup:", lookupErr.message);
        return jsonErr("Failed to verify household number", 500);
      }

      if (existingHouse &&
          (existingHouse.status !== "unclaimed" || existingHouse.is_committee_managed)) {
        return jsonErr(
          `A household with house number ${canonicalHouseNumber} is already registered or active (status: ${existingHouse.status})`,
          409,
        );
      }

      // Committee-managed households are offline records only: no Auth user,
      // phone identity, or household_users mapping is created.
      if (committeeManaged) {
        let houseRecord: Record<string, unknown> | null = null;
        let createdHouseId: string | null = null;
        let createdDetailsId: string | null = null;
        let existingHouseModified = false;
        try {
          if (existingHouse) {
            const { data, error } = await adminClient
              .from("houses")
              .update({
                status: "pending",
                is_approved: false,
                is_committee_managed: true,
                phone_number: contactPhone,
                claimed_at: new Date().toISOString(),
                mahall_ward_number: wardNumber || existingHouse.mahall_ward_number,
                locality: locality || existingHouse.locality,
              })
              .eq("id", existingHouse.id)
              .select("id, mahall_house_number, status, is_approved, is_committee_managed, mahall_ward_number, locality")
              .single();
            if (error || !data) throw new Error(`Failed to claim house record: ${error?.message}`);
            existingHouseModified = true;
            houseRecord = data;
          } else {
            const { data, error } = await adminClient
              .from("houses")
              .insert({
                mahall_house_number: canonicalHouseNumber,
                phone_number: contactPhone,
                pin: null,
                status: "pending",
                is_approved: false,
                is_committee_managed: true,
                claimed_at: new Date().toISOString(),
                mahall_ward_number: wardNumber,
                locality,
              })
              .select("id, mahall_house_number, status, is_approved, is_committee_managed, mahall_ward_number, locality")
              .single();
            if (error || !data) throw new Error(`Failed to create house record: ${error?.message}`);
            createdHouseId = data.id;
            houseRecord = data;
          }

          const { data: details, error } = await adminClient
            .from("house_details")
            .insert({
              house_id: houseRecord.id,
              mahall_house_number: canonicalHouseNumber,
              head_name: headName,
              house_name: houseName,
              phone_number: contactPhone,
              mahall_ward_number: wardNumber,
              locality,
            })
            .select("id")
            .single();
          if (error || !details) throw new Error(`Failed to initialize household details: ${error?.message}`);
          createdDetailsId = details.id;

          return jsonOk({
            household: houseRecord,
            message: "Committee-managed household registered successfully",
          }, 201);
        } catch (dbErr) {
          const cleanupErrors: string[] = [];
          if (createdDetailsId) {
            const { error } = await adminClient.from("house_details").delete().eq("id", createdDetailsId);
            if (error) cleanupErrors.push(`house details: ${error.message}`);
          }
          if (createdHouseId) {
            const { error } = await adminClient.from("houses").delete().eq("id", createdHouseId);
            if (error) cleanupErrors.push(`new house: ${error.message}`);
          } else if (existingHouseModified && existingHouse) {
            const { error } = await adminClient.from("houses").update({
              status: existingHouse.status,
              is_approved: existingHouse.is_approved,
              is_committee_managed: existingHouse.is_committee_managed,
              phone_number: existingHouse.phone_number,
              claimed_at: existingHouse.claimed_at,
              mahall_ward_number: existingHouse.mahall_ward_number,
              locality: existingHouse.locality,
            }).eq("id", existingHouse.id);
            if (error) cleanupErrors.push(`official house restore: ${error.message}`);
          }
          if (cleanupErrors.length) console.error("staff offline household rollback failed:", cleanupErrors);
          return jsonErr(
            cleanupErrors.length
              ? "Failed to establish household records; rollback requires review"
              : dbErr instanceof Error ? dbErr.message : "Failed to establish household records",
            500,
          );
        }
      }

      const loginPhone = normalisePhone(rawLoginPhone);
      if (!loginPhone || !/^[6-9]\d{9}$/.test(loginPhone)) {
        return jsonErr(
          "Invalid login mobile number. Provide a valid 10-digit Indian mobile number.",
          400,
        );
      }

      if (!password || password.length < 6 || password.length > 72) {
        return jsonErr("Password must be between 6 and 72 characters long", 400);
      }
      if (confirmPassword && password !== confirmPassword) {
        return jsonErr("Passwords do not match", 400);
      }

      // 1. Enforce phone uniqueness across identities, houses, and committee members
      const [
        { data: existingIdentity },
        { data: existingHouseWithPhone },
        { data: existingCommitteeWithPhone },
      ] = await Promise.all([
        adminClient
          .from("user_phone_identities")
          .select("user_id")
          .eq("phone_number", loginPhone)
          .maybeSingle(),
        adminClient
          .from("houses")
          .select("id")
          .eq("phone_number", loginPhone)
          .maybeSingle(),
        adminClient
          .from("committee_members")
          .select("id")
          .eq("phone_number", loginPhone)
          .maybeSingle(),
      ]);

      if (existingIdentity || existingHouseWithPhone || existingCommitteeWithPhone) {
        return jsonErr(
          "This login mobile number is already registered to another account",
          409,
        );
      }

      // 2. A resident registration cannot claim an official house that already
      // has a phone number assigned to it.
      if (existingHouse?.phone_number) {
        return jsonErr(
          `A household with house number ${canonicalHouseNumber} already has a registered phone number`,
          409,
        );
      }

      // 3. Create resident Supabase Auth user
      const canonicalEmail = `${loginPhone}@accounts.ramapuram-mahall.local`;
      const { data: authData, error: authErr } = await adminClient.auth.admin.createUser({
        email: canonicalEmail,
        password: password,
        email_confirm: true,
        user_metadata: {
          phone_number: loginPhone,
          mahall_house_number: canonicalHouseNumber,
          phone_verified: false,
          claim_type: "committee_assisted",
          created_by_staff_id: caller.id,
        },
      });

      if (authErr || !authData?.user) {
        console.error("staff create household: auth creation failed:", authErr?.message);
        return jsonErr(
          authErr?.message || "Failed to create resident authentication account",
          400,
        );
      }

      const residentUserId = authData.user.id;
      let houseRecord: Record<string, unknown> | null = null;
      let createdHouseId: string | null = null;
      let createdDetailsId: string | null = null;
      let existingHouseModified = false;

      try {
        // a. Insert user_phone_identities
        const { error: phoneIdentErr } = await adminClient
          .from("user_phone_identities")
          .insert({
            user_id: residentUserId,
            phone_number: loginPhone,
            updated_at: new Date().toISOString(),
          });
        if (phoneIdentErr) {
          throw new Error(`Failed to map phone identity: ${phoneIdentErr.message}`);
        }

        // b. Claim or insert house record in draft status
        if (existingHouse) {
          const { data: updatedHouse, error: updateErr } = await adminClient
            .from("houses")
            .update({
              status: "draft",
              is_approved: false,
              is_committee_managed: false,
              phone_number: loginPhone,
              claimed_at: new Date().toISOString(),
              mahall_ward_number: wardNumber || existingHouse.mahall_ward_number,
              locality: locality || existingHouse.locality,
            })
            .eq("id", existingHouse.id)
            .select("id, mahall_house_number, status, is_approved, is_committee_managed, mahall_ward_number, locality")
            .single();

          if (updateErr || !updatedHouse) {
            throw new Error(`Failed to claim house record: ${updateErr?.message}`);
          }
          existingHouseModified = true;
          houseRecord = updatedHouse;
        } else {
          const { data: newHouse, error: insertErr } = await adminClient
            .from("houses")
            .insert({
              mahall_house_number: canonicalHouseNumber,
              phone_number: loginPhone,
              pin: null,
              status: "draft",
              is_approved: false,
              is_committee_managed: false,
              claimed_at: new Date().toISOString(),
              mahall_ward_number: wardNumber,
              locality: locality,
            })
            .select("id, mahall_house_number, status, is_approved, is_committee_managed, mahall_ward_number, locality")
            .single();

          if (insertErr || !newHouse) {
            throw new Error(
              insertErr?.code === "23505"
                ? "A household with this house number already exists"
                : `Failed to create house record: ${insertErr?.message}`,
            );
          }
          createdHouseId = newHouse.id;
          houseRecord = newHouse;
        }

        // c. Link household_users
        const { error: userLinkErr } = await adminClient
          .from("household_users")
          .insert({
            user_id: residentUserId,
            house_id: houseRecord.id,
          });
        if (userLinkErr) {
          throw new Error(`Failed to link household user: ${userLinkErr.message}`);
        }

        // d. Insert house_details
        const { data: newDetails, error: detailsErr } = await adminClient
          .from("house_details")
          .insert({
            house_id: houseRecord.id,
            mahall_house_number: canonicalHouseNumber,
            head_name: headName,
            house_name: houseName,
            phone_number: contactPhone,
            mahall_ward_number: wardNumber,
            locality: locality,
          })
          .select("id")
          .single();
        if (detailsErr || !newDetails) {
          throw new Error(`Failed to initialize household details: ${detailsErr.message}`);
        }
        createdDetailsId = newDetails.id;

        return jsonOk({
          household: houseRecord,
          resident_user_id: residentUserId,
          message: "Household registered successfully in draft status",
        }, 201);
      } catch (dbErr) {
        console.error("staff create household db failure:", dbErr);
        // Compensate only resources created by this registration. Each result is
        // checked so an incomplete rollback is visible for manual recovery.
        const cleanupErrors: string[] = [];
        const { error: unlinkErr } = await adminClient
          .from("household_users")
          .delete()
          .eq("user_id", residentUserId);
        if (unlinkErr) cleanupErrors.push(`household user: ${unlinkErr.message}`);

        const { error: identityDeleteErr } = await adminClient
          .from("user_phone_identities")
          .delete()
          .eq("user_id", residentUserId);
        if (identityDeleteErr) cleanupErrors.push(`phone identity: ${identityDeleteErr.message}`);

        if (createdDetailsId) {
          const { error } = await adminClient
            .from("house_details")
            .delete()
            .eq("id", createdDetailsId);
          if (error) cleanupErrors.push(`house details: ${error.message}`);
        }

        if (createdHouseId) {
          const { error } = await adminClient
            .from("houses")
            .delete()
            .eq("id", createdHouseId);
          if (error) cleanupErrors.push(`new house: ${error.message}`);
        } else if (existingHouseModified && existingHouse) {
          const { error } = await adminClient
            .from("houses")
            .update({
              status: existingHouse.status,
              is_approved: existingHouse.is_approved,
              is_committee_managed: existingHouse.is_committee_managed,
              phone_number: existingHouse.phone_number,
              claimed_at: existingHouse.claimed_at,
              mahall_ward_number: existingHouse.mahall_ward_number,
              locality: existingHouse.locality,
            })
            .eq("id", existingHouse.id);
          if (error) cleanupErrors.push(`official house restore: ${error.message}`);
        }

        const { error: authDeleteErr } = await adminClient.auth.admin.deleteUser(residentUserId);
        if (authDeleteErr) cleanupErrors.push(`Auth user: ${authDeleteErr.message}`);
        if (cleanupErrors.length) {
          console.error("staff resident household rollback failed:", cleanupErrors);
        }
        return jsonErr(
          cleanupErrors.length
            ? "Failed to establish household records; rollback requires review"
            : dbErr instanceof Error ? dbErr.message : "Failed to establish household records",
          500,
        );
      }
    }

    case "save_house_details": {
      if (isAdmin || caller.role === "committee") {
        return jsonErr(
          "Forbidden: household details are read-only in Admin and Committee portals.",
          403,
        );
      }
      return jsonErr("Forbidden", 403);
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

    case "export_backup": {
      if (
        !callerUser?.id ||
        !caller.is_active ||
        (!isAdmin && caller.role !== "committee")
      ) {
        return jsonErr(
          "Forbidden: only active Admin or Committee accounts can export backups",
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
              "Forbidden: active admin or committee membership required for backup export",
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

      // Query unfinished committee_removal cleanup jobs
      const { data: pendingCleanups, error: pendingErr } = await adminClient
        .from("pending_auth_cleanups")
        .select("committee_member_id, status, attempts, last_attempt_at, created_at")
        .eq("reason", "committee_removal")
        .neq("status", "completed");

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

        // Verify mapped Auth user has an actual household relationship
        const { data: householdUser, error: huErr } = await adminClient
          .from("household_users")
          .select("id, house_id")
          .eq("user_id", existingIdentity.user_id)
          .maybeSingle();

        if (huErr) {
          console.error("create household relationship check:", huErr.message);
          return jsonErr("Failed to verify household relationship", 500);
        }
        if (!householdUser) {
          return jsonErr(
            "An existing user identity exists for this phone number, but no associated household relationship was found.",
            400,
          );
        }

        // Verify Auth user is not already linked to committee_members
        const { data: existingCmUser, error: cmLookupErr } = await adminClient
          .from("committee_members")
          .select("id")
          .eq("user_id", existingIdentity.user_id)
          .maybeSingle();

        if (cmLookupErr) {
          console.error("create committee user lookup:", cmLookupErr.message);
          return jsonErr("Failed to verify committee member status", 500);
        }
        if (existingCmUser) {
          return jsonErr(
            "This user is already registered as a committee member.",
            409,
          );
        }

        // Link existing user to committee_members without generating/changing password
        const { data: newMember, error: insertErr } = await adminClient
          .from("committee_members")
          .insert({
            name,
            phone_number: phone,
            role: "committee",
            is_active: true,
            user_id: existingIdentity.user_id,
          })
          .select("id, name, phone_number, role, is_active, created_at")
          .single();

        if (insertErr || !newMember) {
          console.error("db insert committee_members (existing account):", insertErr?.message);
          if (insertErr?.code === "23505") {
            return jsonErr(
              "A committee member with this phone number or identity already exists.",
              409,
            );
          }
          return jsonErr("Failed to link committee member record", 500);
        }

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
        const recovered = await finishPhoneOperation(pendingOperation);
        if ("response" in recovered) return recovered.response;
        const isRetry =
          requestedPhone === pendingOperation.desired_phone &&
          (requestedName === null
            ? !pendingOperation.name_requested
            : pendingOperation.name_requested &&
              requestedName === pendingOperation.desired_name);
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

      if (requestedPhone === null) {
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
        return jsonOk({ member: updated });
      }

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

      const completed = await finishPhoneOperation(createdOperation);
      if ("response" in completed) return completed.response;
      if (completed.nameConflict) {
        return jsonErr(
          "The phone was synchronized, but the requested name was not applied because it changed concurrently.",
          409,
        );
      }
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
        const recovered = await finishPhoneOperation(pendingOperation);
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
      if (!committeeMemberId) {
        return jsonErr("'committee_member_id' is required", 400);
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
    // Blocked for inactive accounts and admin accounts.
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

      const tempPassword = generateTemporaryPassword();

      const { error: pwErr } = await adminClient.auth.admin.updateUserById(
        target.user_id,
        { password: tempPassword },
      );
      if (pwErr) {
        console.error("reset_password:", pwErr.message);
        return jsonErr("Failed to reset password", 500);
      }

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

    // Unknown action
    default:
      return jsonErr(
        `Unknown action '${action}'. Valid: profile | dashboard_summary | remove_household | archive_house | approve_household | list_households | get_household | get_member | create_household | save_house_details | save_member | export_backup | list | create | update | remove | retry_auth_cleanup | reset_password | change_own_password`,
        400,
      );
  }
});
