// register-household/index.ts
// Supabase Edge Function — Public Household Self-Registration & Atomic Claim
//
// This is an intentionally public endpoint (verify_jwt = false).
// It permits residents to register using a new Mahall house number or claim an existing
// unclaimed house without pre-existing records, validates the resident's
// mobile numbers and password, enforces anti-enumeration and concurrency-safe database rate limiting,
// creates the canonical Supabase Auth identity (${phone}@accounts.ramapuram-mahall.local)
// marked explicitly as unverified, and atomically invokes the privileged claim_household_for_user RPC.
// If any database step fails, it verifies database state before compensating by deleting the Auth user.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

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

function normalisePhone(raw: string): string | null {
  const digits = raw.replace(/\D/g, "");
  if (digits.length === 10) return digits;
  if (digits.length === 11 && digits.startsWith("0")) return digits.slice(1);
  if (digits.length === 12 && digits.startsWith("91")) return digits.slice(2);
  if (digits.length === 13 && digits.startsWith("091")) return digits.slice(3);
  return null;
}

function extractClientIp(req: Request): string {
  // Cloudflare Connecting IP is set by Cloudflare edge proxy when deployed.
  const cfIp = req.headers.get("cf-connecting-ip");
  if (cfIp) return cfIp.trim();

  const realIp = req.headers.get("x-real-ip");
  if (realIp) return realIp.trim();

  // If using X-Forwarded-For, the rightmost entry is appended by the nearest trusted reverse proxy hop.
  const forwarded = req.headers.get("x-forwarded-for");
  if (forwarded) {
    const parts = forwarded.split(",").map((p) => p.trim()).filter(Boolean);
    if (parts.length > 0) {
      return parts[parts.length - 1];
    }
  }

  return "unknown";
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return corsOk();
  }

  if (req.method !== "POST") {
    return jsonErr("Method not allowed", 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!supabaseUrl || !serviceRoleKey) {
    console.error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
    return jsonErr("Server configuration error", 500);
  }

  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  });

  let body: Record<string, unknown>;
  try {
    const text = await req.text();
    if (text.length > 8192) {
      return jsonErr("Request payload exceeds maximum permitted size", 413);
    }
    body = JSON.parse(text);
  } catch {
    return jsonErr("Invalid JSON payload", 400);
  }

  const rawHouseNumber =
    typeof body.mahall_house_number === "string"
      ? body.mahall_house_number.trim().toUpperCase()
      : "";
  const rawHouseName =
    typeof body.house_name === "string" ? body.house_name.trim() : "";
  const rawHeadName =
    typeof body.head_name === "string" ? body.head_name.trim() : "";
  const rawContactPhone =
    typeof body.contact_phone === "string" ? body.contact_phone.trim() : "";
  const rawPhone =
    typeof body.phone_number === "string" ? body.phone_number.trim() : "";
  const rawPassword =
    typeof body.password === "string" ? body.password : "";
  const rawConfirmPassword =
    typeof body.confirm_password === "string" ? body.confirm_password : "";

  if (!rawHouseNumber) {
    return jsonErr("Mahall house number is required", 400);
  }
  if (rawHouseNumber.length > 20) {
    return jsonErr("Invalid Mahall house number format", 400);
  }
  if (!rawHouseName) {
    return jsonErr("House name is required", 400);
  }
  if (!rawHeadName) {
    return jsonErr("Head of household name is required", 400);
  }
  if (!rawContactPhone) {
    return jsonErr("Household contact phone is required", 400);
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

  const contactPhone = normalisePhone(rawContactPhone);
  if (!contactPhone || !/^[6-9]\d{9}$/.test(contactPhone)) {
    return jsonErr(
      "Invalid household contact phone. Provide a valid 10-digit Indian mobile number.",
      400,
    );
  }

  const ipAddress = extractClientIp(req);

  // --- Concurrency-Safe Database-Side Rate Limiter ---
  const { data: rateLimitResult, error: rateLimitErr } = await adminClient.rpc(
    "check_and_record_registration_attempt",
    {
      p_phone_number: phone,
      p_mahall_house_number: rawHouseNumber,
      p_ip_address: ipAddress,
      p_window_minutes: 15,
      p_max_phone_attempts: 5,
      p_max_house_attempts: 5,
    },
  );

  if (rateLimitErr || !rateLimitResult) {
    console.error("register-household: rate limit check failed", rateLimitErr?.code);
    return jsonErr("Registration service temporarily unavailable. Please try again.", 500);
  }

  if (!rateLimitResult.allowed) {
    return jsonErr(
      "Too many registration attempts. Please wait 15 minutes before trying again.",
      429,
    );
  }

  const operationUuid = rateLimitResult.operation_uuid;

  // --- 1. Verify house eligibility & prevent claiming houses with pre-existing records ---
  const { data: house, error: houseErr } = await adminClient
    .from("houses")
    .select("id, mahall_house_number, status, phone_number, is_committee_managed")
    .eq("mahall_house_number", rawHouseNumber)
    .maybeSingle();

  if (houseErr) {
    console.error("register-household: house lookup failed", houseErr.code);
    return jsonErr("Failed to verify Mahall house record", 500);
  }

  let hasExistingData = false;
  if (house) {
    const [{ count: detailsCount }, { count: membersCount }, { count: usersCount }] =
      await Promise.all([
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

    hasExistingData =
      (detailsCount ?? 0) > 0 || (membersCount ?? 0) > 0 || (usersCount ?? 0) > 0;
  }

  const isHouseIneligible =
    house !== null &&
    (house.is_committee_managed ||
      house.status !== "unclaimed" ||
      Boolean(house.phone_number) ||
      hasExistingData);

  if (isHouseIneligible) {
    await adminClient
      .from("household_registration_operations")
      .update({
        status: "failed",
        error_code: "house_ineligible",
        updated_at: new Date().toISOString(),
      })
      .eq("operation_uuid", operationUuid);

    // ANTI-ENUMERATION: Generic unified response for all ineligible houses
    return jsonErr(
      "Unable to register this Mahall House Number online. If this is your house, please contact the Mahall Committee office.",
      400,
    );
  }

  // --- 2. Enforce global phone uniqueness across all account identities ---
  const [{ data: existingIdentity }, { data: existingHouseWithPhone }] =
    await Promise.all([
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

  if (existingIdentity || existingHouseWithPhone) {
    await adminClient
      .from("household_registration_operations")
      .update({
        status: "failed",
        error_code: "phone_ineligible",
        updated_at: new Date().toISOString(),
      })
      .eq("operation_uuid", operationUuid);

    // ANTI-ENUMERATION: Generic response for already registered mobile numbers
    return jsonErr(
      "Unable to register with this mobile number. If you already have an account, please sign in, or contact the Mahall Committee office.",
      400,
    );
  }

  // --- 3. Create Canonical Supabase Auth user ---
  const canonicalEmail = `${phone}@accounts.ramapuram-mahall.local`;
  let createdUserId: string | null = null;
  let claimRpcStarted = false;

  try {
    let authCreationError: {
      message?: string;
      status?: number;
      code?: string;
    } | null = null;
    let createdUser: { id: string; user_metadata?: Record<string, unknown> } | null = null;

    try {
      const { data: authData, error: authErr } =
        await adminClient.auth.admin.createUser({
          email: canonicalEmail,
          password: rawPassword,
          email_confirm: true,
          user_metadata: {
            phone_number: phone,
            mahall_house_number: rawHouseNumber,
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
            code: (authErr as { code?: string }).code,
          };
        } else {
          authCreationError = {
            message: "Missing user in createUser response",
          };
        }
      } else {
        createdUser = authData.user;
      }
    } catch (createThrown) {
      let errMessage = "Unknown error during user creation";
      let errStatus: number | undefined;
      let errCode: string | undefined;

      if (typeof createThrown === "object" && createThrown !== null) {
        const candidate = createThrown as Record<string, unknown>;
        if (typeof candidate.message === "string") {
          errMessage = candidate.message;
        }
        if (typeof candidate.status === "number") {
          errStatus = candidate.status;
        }
        if (typeof candidate.code === "string") {
          errCode = candidate.code;
        }
      } else if (createThrown !== undefined && createThrown !== null) {
        errMessage = String(createThrown);
      }

      authCreationError = {
        message: errMessage,
        status: errStatus,
        code: errCode,
      };
    }

    if (!createdUser) {
      console.warn(
        "register-household: auth.createUser unconfirmed, looking up canonical email:",
        authCreationError?.message,
      );

      // On an ambiguous creation error, attempt an exact supported lookup using admin.listUsers
      let matchedUser: {
        id: string;
        email?: string;
        user_metadata?: Record<string, unknown>;
      } | null = null;
      let lookupCompleted = false;
      let page = 1;
      const maxPages = 5;

      while (page <= maxPages) {
        try {
          const { data: listData, error: listErr } =
            await adminClient.auth.admin.listUsers({ page, perPage: 100 });
          if (listErr) {
            console.error(
              "register-household: listUsers returned error:",
              listErr.message || listErr,
            );
            break;
          }
          if (!listData?.users) {
            break;
          }
          const found = listData.users.find(
            (u) => u.email?.toLowerCase() === canonicalEmail.toLowerCase(),
          );
          if (found) {
            matchedUser = found;
            lookupCompleted = true;
            break;
          }
          if (listData.users.length < 100) {
            lookupCompleted = true;
            break;
          }
          page++;
        } catch (listThrown) {
          console.error(
            "register-household: exception during listUsers lookup:",
            listThrown,
          );
          break;
        }
      }

      if (
        matchedUser &&
        matchedUser.user_metadata?.registration_operation_uuid === operationUuid
      ) {
        // Positively identified: this account was created by the current operation
        console.info(
          `register-household: recovered matching Auth user ${matchedUser.id} for operation ${operationUuid}`,
        );
        createdUser = matchedUser;
      } else {
        // Positively identified duplicate: exact email match with different/missing UUID,
        // or Auth creation returned a verified duplicate error code.
        const isDuplicateAuthCode =
          authCreationError?.code === "email_exists" ||
          authCreationError?.code === "user_already_exists";

        const isConfirmedDuplicate =
          Boolean(matchedUser) || Boolean(isDuplicateAuthCode);

        const errorCode = isConfirmedDuplicate
          ? "phone_already_registered"
          : lookupCompleted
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
              opUpdateErr.message,
            );
          }
        } catch (opUpdateThrown) {
          console.error(
            `register-household: exception updating operation to ${errorCode}:`,
            opUpdateThrown,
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
    const { data: updateData, error: updateErr } = await adminClient
      .from("household_registration_operations")
      .update({
        auth_user_id: createdUserId,
        status: "auth_created",
        updated_at: new Date().toISOString(),
      })
      .eq("operation_uuid", operationUuid)
      .select("operation_uuid, status, auth_user_id")
      .maybeSingle();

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
      // If update response is uncertain or did not return a confirmed matching row,
      // perform a separate read-back query for the same operation
      console.warn(
        "register-household: operation update response uncertain, performing read-back",
        updateErr?.message,
      );

      const { data: readBack, error: readBackErr } = await adminClient
        .from("household_registration_operations")
        .select("operation_uuid, status, auth_user_id")
        .eq("operation_uuid", operationUuid)
        .maybeSingle();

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
      // Pre-RPC abortion: claimRpcStarted remains false throughout this branch.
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
          `COMPENSATION ALERT: Failed to delete Auth user ${createdUserId} after unconfirmed operation status:`,
          delAuthErrorMessage,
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
              updateOpErr.message,
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to compensation_failed:",
            updateThrown,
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
              cleanupInsertErr.message,
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL: Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown,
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
              updateOpErr.message,
            );
          }
        } catch (updateThrown) {
          console.error("Exception updating operation to failed:", updateThrown);
        }
      }

      return jsonErr(
        "Registration could not be completed. Please try again later.",
        500,
      );
    }

    // --- 4. Invoke atomic claim RPC with real collected values ---
    claimRpcStarted = true;
    let rpcResult: any = null;
    let rpcErr: any = null;
    let rpcThrown = false;

    try {
      const res = await adminClient.rpc(
        "claim_household_for_user",
        {
          p_operation_uuid: operationUuid,
          p_auth_user_id: createdUserId,
          p_phone_number: phone,
          p_mahall_house_number: rawHouseNumber,
          p_house_name: rawHouseName,
          p_head_name: rawHeadName,
          p_contact_phone: contactPhone,
        },
      );
      rpcResult = res.data;
      rpcErr = res.error;
    } catch (rpcEx) {
      rpcThrown = true;
      console.error(
        "register-household: claim RPC threw transport/network exception:",
        rpcEx,
      );
    }

    if (!rpcThrown && !rpcErr && rpcResult?.success && rpcResult?.house_id) {
      return jsonOk(
        {
          success: true,
          message:
            "Registration successful! Your household account has been created in draft status. Please complete your household details and family members, then submit for approval.",
          house_id: rpcResult.house_id,
          mahall_house_number: rawHouseNumber,
          status: "draft",
        },
        201,
      );
    }

    console.error(
      "register-household: claim RPC returned error/status, verifying database state",
      rpcErr?.code || (rpcThrown ? "rpc_exception" : "claim_rpc_unconfirmed"),
    );

    // Verify actual database state across operations, mappings, and target house
    const [opCheckRes, userMappingRes, targetHouseRes] = await Promise.all([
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
        .from("houses")
        .select("id, status, phone_number")
        .eq("mahall_house_number", rawHouseNumber)
        .maybeSingle(),
    ]);

    const { data: opCheck, error: opCheckErr } = opCheckRes;
    const { data: userMapping, error: userMappingErr } = userMappingRes;
    const { data: targetHouseCheck, error: targetHouseErr } = targetHouseRes;

    // 1. Preserve existing completed-state read-back behavior
    if (!opCheckErr && opCheck?.status === "completed" && opCheck?.house_id) {
      return jsonOk(
        {
          success: true,
          message:
            "Registration successful! Your household account has been created in draft status. Please complete your household details and family members, then submit for approval.",
          house_id: opCheck.house_id,
          mahall_house_number: rawHouseNumber,
          status: "draft",
        },
        201,
      );
    }

    // 2. Definitive database failure verification:
    // Only compensate if RPC returned a definitive PostgreSQL database error
    // and successful database read-backs confirm:
    // - The operation remains auth_created (with no house_id)
    // - No household_users mapping exists for the created user
    // - The target house remains unclaimed with no phone_number
    // - No claim completion is present
    const isDefinitiveDbError =
      !rpcThrown &&
      Boolean(
        rpcErr &&
          typeof rpcErr.code === "string" &&
          /^[0-9A-Z]{5}$/.test(rpcErr.code) &&
          !rpcErr.code.startsWith("08") &&
          rpcErr.code !== "40003",
      );

    const isTargetHouseUnclaimedOrNonExistent =
      !targetHouseErr &&
      (targetHouseCheck === null ||
        (targetHouseCheck.status === "unclaimed" &&
          targetHouseCheck.phone_number === null));

    const isConfirmedUnclaimedFailure =
      isDefinitiveDbError &&
      !opCheckErr &&
      opCheck?.status === "auth_created" &&
      !opCheck.house_id &&
      !userMappingErr &&
      userMapping === null &&
      isTargetHouseUnclaimedOrNonExistent;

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
          `COMPENSATION ALERT: Failed to delete Auth user ${createdUserId} after confirmed claim failure:`,
          delAuthErrorMessage,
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
              updateOpErr.message,
            );
          }
        } catch (updateThrown) {
          console.error(
            "register-household: exception updating operation to compensation_failed:",
            updateThrown,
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
              cleanupInsertErr.message,
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL: Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown,
          );
        }

        return jsonErr(
          "Registration could not be completed. Please try again later.",
          500,
        );
      }

      // Deletion succeeded: mark operation compensated with a safe error code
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
            updateOpErr.message,
          );
        }
      } catch (updateThrown) {
        console.error(
          "register-household: exception updating operation to compensated:",
          updateThrown,
        );
      }

      return jsonErr(
        "Unable to register this household online. If this is your house, please contact the Mahall Committee office.",
        400,
      );
    }

    // Outcome is unknown/uncertain:
    // The claim RPC was dispatched, but completion could not be confirmed.
    // To prevent deleting an Auth account for a household that may have committed,
    // do NOT delete the Auth user, do NOT mark compensated, and do NOT insert pending cleanup.
    // Preserve the existing operation record for later reconciliation.
    console.warn(
      `register-household: claim status unknown for operation ${operationUuid} (user ${createdUserId}). Preserving Auth identity for reconciliation.`,
      opCheckErr?.message,
    );

    return jsonErr(
      "Registration status could not be confirmed. Please try signing in, or contact the Mahall Committee office.",
      500,
    );
  } catch (error) {
    console.error("register-household unhandled error:", error);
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
          `COMPENSATION ALERT (outer catch): Failed to delete Auth user ${createdUserId}:`,
          delAuthErrorMessage,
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
              updateOpErr.message,
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to compensation_failed in outer catch:",
            updateThrown,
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
              cleanupInsertErr.message,
            );
          }
        } catch (cleanupThrown) {
          console.error(
            `CRITICAL (outer catch): Exception recording pending auth cleanup for user ${createdUserId}:`,
            cleanupThrown,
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
              updateOpErr.message,
            );
          }
        } catch (updateThrown) {
          console.error(
            "Exception updating operation to failed in outer catch:",
            updateThrown,
          );
        }
      }
    }
    return jsonErr("An unexpected error occurred during registration", 500);
  }
});
