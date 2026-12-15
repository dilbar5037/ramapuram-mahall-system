// password-recovery/index.ts
// Supabase Edge Function — Household Password Recovery (Self-Service & Committee-Assisted)
//
// Authenticated actions (get_recovery_status, save_security_questions, change_password) validate
// the caller's Bearer JWT via auth.getUser and verify an active household_users link.
// Unauthenticated recovery actions require matching BOTH login mobile number and Mahall house
// number, enforce rate limiting and lockouts, and NEVER expose secrets, hashes, or salts.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  handlePasswordRecoveryRequest,
  jsonErr,
  type RecoveryAdminClient,
} from "./recovery_helpers.ts";

Deno.serve((req: Request, info: Deno.ServeHandlerInfo) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY");

  if (!supabaseUrl || !serviceRoleKey) {
    console.error("password-recovery: missing Supabase environment variables");
    return jsonErr("Server configuration error", 500);
  }

  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  }) as unknown as RecoveryAdminClient;

  return handlePasswordRecoveryRequest(req, adminClient, {
    remoteAddr: info?.remoteAddr,
    verifyCurrentPassword: async (email: string, currentPassword: string) => {
      if (!supabaseAnonKey) {
        console.error("password-recovery: missing SUPABASE_ANON_KEY");
        return { ok: false, error: "misconfigured" };
      }
      const ephemeralClient = createClient(supabaseUrl, supabaseAnonKey, {
        auth: {
          persistSession: false,
          autoRefreshToken: false,
          detectSessionInUrl: false,
        },
      });
      const { error } = await ephemeralClient.auth.signInWithPassword({
        email,
        password: currentPassword,
      });
      return { ok: !error };
    },
  });
});
