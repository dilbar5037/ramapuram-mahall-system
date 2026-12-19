// manage-committee-members/backup_export_admin_only.test.ts
// Static contract tests for Admin-only backup export authorization and active
// members export columns across the Edge Function and PostgreSQL migration.

import assert from "node:assert/strict";

const INDEX_PATH = new URL("./index.ts", import.meta.url);
const MIGRATION_PATH = new URL(
  "../../migrations/20261219180000_admin_only_backup_export_and_member_columns.sql",
  import.meta.url,
);

const NEW_MEMBER_COLUMNS = [
  "unmarried_after_30",
  "education_details",
  "education_status",
  "occupation_details",
  "wants_competitive_exam_training",
] as const;

Deno.test("index.ts export_backup enforces Admin-only access and does not permit committee callers", async () => {
  const indexSource = await Deno.readTextFile(INDEX_PATH);
  const startIdx = indexSource.indexOf('case "export_backup":');
  assert.notEqual(startIdx, -1, 'Missing case "export_backup": in index.ts');
  const nextCaseIdx = indexSource.indexOf('case "list":', startIdx);
  assert.notEqual(nextCaseIdx, -1, 'Missing case "list": after export_backup');
  const exportBlock = indexSource.slice(startIdx, nextCaseIdx);

  assert.equal(
    exportBlock.includes("if (!callerUser?.id || !caller.is_active || !isAdmin)"),
    true,
    "export_backup must require !isAdmin guard",
  );
  assert.equal(
    exportBlock.includes('caller.role !== "committee"'),
    false,
    "export_backup must not allow committee callers",
  );
  assert.equal(
    exportBlock.includes(
      "Forbidden: only active admin accounts can export backup data",
    ),
    true,
    "export_backup must return Admin-only 403 error message",
  );
  assert.equal(
    exportBlock.includes(
      "Forbidden: active admin membership required for backup export",
    ),
    true,
    "export_backup 42501 handler must return Admin-only error message",
  );
  assert.equal(
    exportBlock.includes('action: "export_backup"'),
    true,
    "export_backup activity logging must remain intact",
  );
});

Deno.test("index.ts BACKUP_TABLE_SCHEMA.members includes the 5 new columns and excludes has_serious_illness", async () => {
  const indexSource = await Deno.readTextFile(INDEX_PATH);
  const schemaStart = indexSource.indexOf("const BACKUP_TABLE_SCHEMA");
  assert.notEqual(schemaStart, -1, "Missing BACKUP_TABLE_SCHEMA");
  const membersStart = indexSource.indexOf("members: [", schemaStart);
  assert.notEqual(membersStart, -1, "Missing members schema array");
  const householdUsersStart = indexSource.indexOf(
    "household_users: [",
    membersStart,
  );
  assert.notEqual(householdUsersStart, -1, "Missing household_users schema array");
  const membersBlock = indexSource.slice(membersStart, householdUsersStart);

  for (const col of NEW_MEMBER_COLUMNS) {
    assert.equal(
      membersBlock.includes(`name: "${col}"`),
      true,
      `BACKUP_TABLE_SCHEMA.members missing column ${col}`,
    );
  }
  assert.equal(
    membersBlock.includes("has_serious_illness"),
    false,
    "BACKUP_TABLE_SCHEMA.members must exclude has_serious_illness",
  );
  // Existing trailing column created_at must precede the 5 appended columns
  const createdAtIdx = membersBlock.indexOf('name: "created_at"');
  const firstNewIdx = membersBlock.indexOf(`name: "${NEW_MEMBER_COLUMNS[0]}"`);
  assert.equal(
    createdAtIdx !== -1 && firstNewIdx > createdAtIdx,
    true,
    "New member columns must be appended after created_at",
  );
});

Deno.test("migration 20261219180000 enforces Admin-only, includes 5 new member columns, and excludes legacy/sensitive columns", async () => {
  const sql = await Deno.readTextFile(MIGRATION_PATH);

  assert.equal(
    sql.includes(
      "found and coalesce(v_caller.is_active, false) is true and v_caller.role = 'admin'",
    ),
    true,
    "Migration must enforce active admin role check",
  );
  assert.equal(
    sql.includes("v_caller.role not in ('admin', 'committee')"),
    false,
    "Migration must not permit committee role",
  );
  assert.equal(
    sql.includes(
      "Forbidden: active admin membership required for backup export",
    ),
    true,
    "Migration must raise Admin-only forbidden message",
  );
  assert.equal(
    sql.includes("revoke all on function public.create_backup_export_snapshot"),
    true,
    "Migration must revoke public/anon/authenticated execute",
  );
  assert.equal(
    sql.includes("grant execute on function public.create_backup_export_snapshot"),
    true,
    "Migration must grant execute to service_role",
  );

  // Extract the CTE definitions section so assertion regex checks aren't matched.
  const cteStart = sql.indexOf("src_houses as (");
  const cteEnd = sql.indexOf("all_snapshot_rows as (");
  assert.notEqual(cteStart, -1, "Missing src_houses CTE");
  assert.notEqual(cteEnd, -1, "Missing all_snapshot_rows CTE");
  const cteBlock = sql.slice(cteStart, cteEnd);

  assert.equal(/\bh\.pin\b/i.test(cteBlock), false, "Must exclude h.pin");
  assert.equal(
    /\bration_card_no\b/i.test(cteBlock),
    false,
    "Must exclude ration_card_no",
  );
  assert.equal(
    /\bhas_serious_illness\b/i.test(cteBlock),
    false,
    "Must exclude has_serious_illness",
  );
  assert.equal(
    /\bis_committee_managed\b/i.test(cteBlock),
    false,
    "Must exclude is_committee_managed",
  );
  assert.equal(
    cteBlock.includes("'expected_member_count', hd.expected_member_count"),
    true,
    "src_house_details must include expected_member_count",
  );

  for (const col of NEW_MEMBER_COLUMNS) {
    assert.equal(
      cteBlock.includes(`'${col}', m.${col}`),
      true,
      `src_members must include ${col}`,
    );
  }
});

Deno.test("migration 20261220020000 logs approvals atomically in staff_approve_household and backfills approved houses", async () => {
  const approvalMigrationUrl = new URL(
    "../../migrations/20261220020000_log_household_approvals.sql",
    import.meta.url,
  );
  const sql = await Deno.readTextFile(approvalMigrationUrl);

  assert.equal(
    sql.includes("create or replace function public.staff_approve_household("),
    true,
    "Migration must update public.staff_approve_household",
  );
  assert.equal(
    sql.includes("select cm.id, cm.name, cm.role, cm.is_active"),
    true,
    "staff_approve_household must select committee_members.name",
  );
  assert.equal(
    sql.includes("insert into public.approvals ("),
    true,
    "staff_approve_household must insert into public.approvals",
  );
  assert.equal(
    sql.includes("coalesce(nullif(pg_catalog.btrim(v_staff.name), ''), v_staff.role)"),
    true,
    "approver_name must fall back cleanly to v_staff.role",
  );
  assert.equal(
    sql.includes("revoke all on function public.staff_approve_household(uuid, uuid)"),
    true,
    "Migration must revoke execute from public, anon, authenticated",
  );
  assert.equal(
    sql.includes("grant execute on function public.staff_approve_household(uuid, uuid)"),
    true,
    "Migration must grant execute to service_role",
  );
  assert.equal(
    sql.includes("not exists ("),
    true,
    "Migration must include idempotent backfill check",
  );
  assert.equal(
    sql.includes("Historical Approval"),
    true,
    "Migration backfill must include Historical Approval fallback",
  );
});
