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
  handleRegistrationRequest,
  type RegistrationAdminClient,
} from "./handler.ts";

Deno.serve((req: Request, info: Deno.ServeHandlerInfo) => {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  return handleRegistrationRequest(req, {
    remoteAddr: info?.remoteAddr,
    createAdminClient: () => {
      if (!supabaseUrl || !serviceRoleKey) {
        throw new Error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
      }
      return createClient(supabaseUrl, serviceRoleKey, {
        auth: {
          autoRefreshToken: false,
          persistSession: false,
        },
      }) as unknown as RegistrationAdminClient;
    },
  });
});
