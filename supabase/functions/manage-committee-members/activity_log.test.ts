// manage-committee-members/activity_log.test.ts
// Unit & static contract tests for Admin-only Committee Activity Tracking.

import assert from "node:assert/strict";
import {
  handleListCommitteeActivityLogs,
  recordCommitteeActivity,
  sanitizeActivityMetadata,
} from "./activity_log.ts";
import type { StaffAuthUserLike, StaffCallerRow } from "./head_transfer.ts";

function jsonOk(
  body: unknown,
  status = 200,
  headers: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });
}

function jsonErr(
  message: string,
  status = 400,
  headers: Record<string, string> = {},
  extraFields: Record<string, unknown> = {},
): Response {
  return new Response(JSON.stringify({ ...extraFields, error: message }), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });
}

const ADMIN_CALLER: StaffCallerRow = {
  id: "aaaaaaaa-1111-4111-8111-111111111111",
  user_id: "bbbbbbbb-1111-4111-8111-111111111111",
  name: "Admin User",
  phone_number: "9876543210",
  role: "admin",
  is_active: true,
};

const ADMIN_USER: StaffAuthUserLike = {
  id: ADMIN_CALLER.user_id,
  email: "9876543210@accounts.ramapuram-mahall.local",
};

Deno.test("sanitizeActivityMetadata strips secrets, codes, hashes, tokens, answers, and health keys", () => {
  const cleaned = sanitizeActivityMetadata({
    house_number: "M-101",
    changed_fields: [
      "full_name",
      "has_cancer",
      "is_bedridden",
      "other_health_condition_details",
      "password_hash",
      "occupation",
    ],
    temporary_password: "secret-password",
    reset_code: "123456",
    code_hash: "abc",
    code_salt: "def",
    access_token: "jwt-token",
    apiSecret: "top-secret",
    security_answer_1: "my answer",
    disease: "asthma",
    has_kidney_disease: true,
    has_disability_over_40_percent: false,
    nested: {
      safe_flag: true,
      password: "nope",
      health_note: "hidden",
      label: "x".repeat(260),
    },
  });

  assert.equal(cleaned.house_number, "M-101");
  assert.deepEqual(cleaned.changed_fields, ["full_name", "occupation"]);
  assert.equal("temporary_password" in cleaned, false);
  assert.equal("reset_code" in cleaned, false);
  assert.equal("code_hash" in cleaned, false);
  assert.equal("code_salt" in cleaned, false);
  assert.equal("access_token" in cleaned, false);
  assert.equal("apiSecret" in cleaned, false);
  assert.equal("security_answer_1" in cleaned, false);
  assert.equal("disease" in cleaned, false);
  assert.equal("has_kidney_disease" in cleaned, false);
  assert.equal("has_disability_over_40_percent" in cleaned, false);

  const nested = cleaned.nested as Record<string, unknown>;
  assert.equal(nested.safe_flag, true);
  assert.equal("password" in nested, false);
  assert.equal("health_note" in nested, false);
  assert.equal(typeof nested.label, "string");
  assert.equal((nested.label as string).length <= 200, true);
});

Deno.test("recordCommitteeActivity is fail-soft on DB errors and thrown exceptions", async () => {
  const insertedPayloads: Record<string, unknown>[] = [];
  const origConsoleError = console.error;
  console.error = () => {};

  try {
    // 1. Successful insert uses trusted caller identity and sanitizes metadata
    await recordCommitteeActivity(
      {
        from(table: string) {
          assert.equal(table, "committee_activity_logs");
          return {
            insert(payload: Record<string, unknown>) {
              insertedPayloads.push(payload);
              return Promise.resolve({ error: null });
            },
          };
        },
      },
      ADMIN_CALLER,
      ADMIN_USER,
      {
        category: "account",
        action: "reset_password",
        summary: "Reset committee member password",
        target_type: "committee_member",
        target_id: "cm-2",
        metadata: { temporary_password: "do-not-store", ok: true },
      },
    );
    assert.equal(insertedPayloads.length, 1);
    assert.equal(insertedPayloads[0].actor_committee_member_id, ADMIN_CALLER.id);
    assert.equal(insertedPayloads[0].actor_user_id, ADMIN_USER.id);
    assert.equal(insertedPayloads[0].actor_name, "Admin User");
    assert.equal(insertedPayloads[0].actor_role, "admin");
    assert.deepEqual(insertedPayloads[0].metadata, { ok: true });

    // 2. DB error object never throws
    await recordCommitteeActivity(
      {
        from() {
          return {
            insert() {
              return Promise.resolve({ error: { code: "42P01" } });
            },
          };
        },
      },
      ADMIN_CALLER,
      ADMIN_USER,
      {
        category: "household",
        action: "approve_household",
        summary: "Approved household",
      },
    );

    // 3. Thrown exception never escapes
    await recordCommitteeActivity(
      {
        from() {
          return {
            insert() {
              throw new Error("network boom");
            },
          };
        },
      },
      ADMIN_CALLER,
      ADMIN_USER,
      {
        category: "export",
        action: "export_backup",
        summary: "Started full backup export snapshot",
      },
    );
  } finally {
    console.error = origConsoleError;
  }
});

Deno.test("handleListCommitteeActivityLogs rejects non-Admin callers with 403", async () => {
  let dbCalled = false;
  const res = await handleListCommitteeActivityLogs(
    {
      from() {
        dbCalled = true;
        throw new Error("should not query DB");
      },
    },
    {
      isAdmin: false,
      body: {},
      jsonOk,
      jsonErr,
    },
  );
  assert.equal(res.status, 403);
  assert.equal(dbCalled, false);
  const payload = await res.json();
  assert.equal(payload.error, "Forbidden: Admin access required.");
});

Deno.test("handleListCommitteeActivityLogs returns filtered/paginated logs and actors for Admin", async () => {
  const capturedFilters: Record<string, unknown> = {};
  const sampleLogs = [
    {
      id: "log-1",
      actor_user_id: ADMIN_USER.id,
      actor_name: "Admin User",
      actor_role: "admin",
      category: "household",
      action: "approve_household",
      summary: "Approved household",
      target_type: "house",
      target_id: "h-1",
      target_label: "M-12",
      metadata: {},
      created_at: "2026-12-19T08:00:00Z",
    },
  ];
  const sampleActors = [
    {
      id: ADMIN_CALLER.id,
      user_id: ADMIN_USER.id,
      name: "Admin User",
      role: "admin",
      is_active: true,
    },
  ];

  const mockAdminClient = {
    from(table: string) {
      if (table === "committee_activity_logs") {
        const builder = {
          select(_cols: string, _opts: Record<string, unknown>) {
            return builder;
          },
          order(_col: string, _opts: Record<string, unknown>) {
            return builder;
          },
          range(from: number, to: number) {
            capturedFilters.range = [from, to];
            return builder;
          },
          eq(col: string, val: unknown) {
            capturedFilters[col] = val;
            return builder;
          },
          or(expr: string) {
            capturedFilters.or = expr;
            return builder;
          },
          then(
            onFulfilled: (v: {
              data: typeof sampleLogs;
              error: null;
              count: number;
            }) => unknown,
          ) {
            return Promise.resolve({
              data: sampleLogs,
              error: null,
              count: 5,
            }).then(onFulfilled);
          },
        };
        return builder;
      }
      if (table === "committee_members") {
        return {
          select() {
            return {
              order() {
                return Promise.resolve({ data: sampleActors, error: null });
              },
            };
          },
        };
      }
      throw new Error(`Unexpected table: ${table}`);
    },
  };

  const res = await handleListCommitteeActivityLogs(mockAdminClient, {
    isAdmin: true,
    body: {
      category: "household",
      actor_role: "admin",
      actor_user_id: ADMIN_USER.id,
      search: "M-12%,()",
      limit: 2,
      offset: 0,
    },
    jsonOk,
    jsonErr,
  });

  assert.equal(res.status, 200);
  const payload = await res.json();
  assert.deepEqual(payload.logs, sampleLogs);
  assert.equal(payload.total_count, 5);
  assert.equal(payload.has_more, true);
  assert.deepEqual(payload.actors, sampleActors);

  assert.equal(capturedFilters.category, "household");
  assert.equal(capturedFilters.actor_role, "admin");
  assert.equal(capturedFilters.actor_user_id, ADMIN_USER.id);
  assert.deepEqual(capturedFilters.range, [0, 1]);
  assert.equal(
    capturedFilters.or,
    "summary.ilike.%M-12%,actor_name.ilike.%M-12%,target_label.ilike.%M-12%,action.ilike.%M-12%",
  );
});

Deno.test("static contracts: 20261219120000 migration is append-only and index.ts wires exactly the 21 actions", () => {
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261219120000_committee_activity_logs.sql",
      import.meta.url,
    ),
  );
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );

  // Migration security contracts
  assert.equal(migrationSql.includes("public.committee_activity_logs"), true);
  assert.equal(migrationSql.includes("enable row level security;"), true);
  assert.equal(
    migrationSql.includes(
      "revoke all on table public.committee_activity_logs\n  from public, anon, authenticated, service_role;",
    ),
    true,
  );
  assert.equal(
    migrationSql.includes(
      "grant select, insert on table public.committee_activity_logs\n  to service_role;",
    ),
    true,
  );
  assert.equal(
    migrationSql.includes("actor_committee_member_id uuid null,"),
    true,
  );
  assert.equal(migrationSql.includes("references public.committee_members"), false);

  // Reader action wired
  assert.equal(
    indexSource.includes('case "list_committee_activity_logs":'),
    true,
  );
  assert.equal(
    indexSource.includes("handleListCommitteeActivityLogs("),
    true,
  );

  // All 21 tracked actions wired
  const expectedActions = [
    // household (6)
    "approve_household",
    "submit_household",
    "remove_household",
    "archive_house",
    "save_house_details",
    "reconcile_expected_member_count",
    // member (6)
    "add_legacy_approved_head",
    "add_legacy_approved_family_member",
    "update_member",
    "delete_member",
    "designate_approved_existing_head",
    "transfer_household_head",
    // account (8)
    "issue_password_reset_code",
    "cancel_password_reset_request",
    "issue_staff_password_reset_code",
    "cancel_staff_password_reset_request",
    "create",
    "update",
    "remove",
    "reset_password",
    // export (1)
    "export_backup",
  ];
  for (const act of expectedActions) {
    if (
      act === "add_legacy_approved_head" ||
      act === "add_legacy_approved_family_member"
    ) {
      assert.equal(
        indexSource.includes(`case "${act}":`) &&
          indexSource.includes("action: action,"),
        true,
        `Missing activity logging for ${act}`,
      );
    } else {
      assert.equal(
        indexSource.includes(`action: "${act}"`),
        true,
        `Missing activity logging for ${act}`,
      );
    }
  }

  // Excluded actions must NOT call recordCommitteeActivity
  for (const excluded of [
    "profile",
    "dashboard_summary",
    "list_households",
    "get_household",
    "get_member",
    "list",
    "list_password_reset_requests",
    "list_staff_password_reset_requests",
    "change_own_password",
    "retry_auth_cleanup",
    "save_member",
  ]) {
    assert.equal(
      indexSource.includes(`action: "${excluded}"`),
      false,
      `Excluded action ${excluded} must not be logged`,
    );
  }
});
