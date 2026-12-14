// register-household/index.ts
// Supabase Edge Function — Public Household Self-Registration & Atomic Claim
//
// This is an intentionally public endpoint (verify_jwt = false).
// It delegates request handling to ./handler.ts using Supabase Auth Admin API
// and hardened O(1) PostgreSQL RPCs for rate limiting, canonical house lookups,
// and ambiguous Auth-user recovery.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  generateSaltHex,
  hashSecret,
  SECURITY_QUESTION_1,
  SECURITY_QUESTION_2,
  validateSecurityAnswer,
} from "../_shared/password_recovery_crypto.ts";
import {
  handleRegistrationRequest,
  type RegistrationAdminClient,
} from "./handler.ts";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req: Request, info: Deno.ServeHandlerInfo) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  const createPrivilegedClient = () => {
    if (!supabaseUrl || !serviceRoleKey) {
      throw new Error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
    }
    return createClient(supabaseUrl, serviceRoleKey, {
      auth: {
        autoRefreshToken: false,
        persistSession: false,
      },
    });
  };

  let forwardReq = req;
  let validatedSecurityAnswers: { normalized1: string; normalized2: string } | null =
    null;

  if (req.method === "POST") {
    const rawBodyText = await req.text();
    forwardReq = new Request(req.url, {
      method: req.method,
      headers: req.headers,
      body: rawBodyText,
    });

    if (rawBodyText.length <= 8192) {
      try {
        const parsed = JSON.parse(rawBodyText) as Record<string, unknown>;
        if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
          const rawAns1 = parsed.security_answer_1;
          const rawAns2 = parsed.security_answer_2;
          const hasAns1 =
            rawAns1 !== undefined &&
            rawAns1 !== null &&
            String(rawAns1).trim().length > 0;
          const hasAns2 =
            rawAns2 !== undefined &&
            rawAns2 !== null &&
            String(rawAns2).trim().length > 0;

          if (hasAns1 || hasAns2) {
            const check1 = validateSecurityAnswer(
              rawAns1,
              `Security question 1 (${SECURITY_QUESTION_1})`,
            );
            if (!check1.ok) {
              return new Response(JSON.stringify({ error: check1.error }), {
                status: 400,
                headers: {
                  ...CORS_HEADERS,
                  "Cache-Control": "no-store",
                  "Content-Type": "application/json",
                },
              });
            }
            const check2 = validateSecurityAnswer(
              rawAns2,
              `Security question 2 (${SECURITY_QUESTION_2})`,
            );
            if (!check2.ok) {
              return new Response(JSON.stringify({ error: check2.error }), {
                status: 400,
                headers: {
                  ...CORS_HEADERS,
                  "Cache-Control": "no-store",
                  "Content-Type": "application/json",
                },
              });
            }
            validatedSecurityAnswers = {
              normalized1: check1.normalized,
              normalized2: check2.normalized,
            };
          }
        }
      } catch {
        // Leave JSON validation to handleRegistrationRequest cleanly
      }
    }
  }

  const response = await handleRegistrationRequest(forwardReq, {
    remoteAddr: info?.remoteAddr,
    createAdminClient: () =>
      createPrivilegedClient() as unknown as RegistrationAdminClient,
  });

  if (validatedSecurityAnswers && response.status >= 200 && response.status < 300) {
    try {
      const cloned = response.clone();
      const body = (await cloned.json()) as Record<string, unknown>;
      const houseId = typeof body?.house_id === "string" ? body.house_id : "";
      if (houseId) {
        const adminClient = createPrivilegedClient();
        const { data: hhUser } = await adminClient
          .from("household_users")
          .select("user_id")
          .eq("house_id", houseId)
          .maybeSingle();

        if (hhUser && typeof hhUser.user_id === "string") {
          const salt = generateSaltHex();
          const [answer1Hash, answer2Hash] = await Promise.all([
            hashSecret(validatedSecurityAnswers.normalized1, salt),
            hashSecret(validatedSecurityAnswers.normalized2, salt),
          ]);
          const nowIso = new Date().toISOString();
          await adminClient
            .from("household_security_questions")
            .upsert(
              {
                user_id: hhUser.user_id,
                house_id: houseId,
                answer_1_hash: answer1Hash,
                answer_2_hash: answer2Hash,
                salt,
                failed_attempts: 0,
                locked_until: null,
                updated_at: nowIso,
              },
              { onConflict: "user_id" },
            );
        }
      }
    } catch (err) {
      console.error(
        "register-household: failed to persist optional security questions:",
        err instanceof Error ? err.name : "UnknownError",
      );
    }
  }

  return response;
});
