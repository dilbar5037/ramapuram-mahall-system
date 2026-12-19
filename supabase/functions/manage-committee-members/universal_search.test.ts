// manage-committee-members/universal_search.test.ts
// Static contract tests for Admin & Committee Universal Filter & Sort.

import assert from "node:assert/strict";

const INDEX_PATH = new URL("./index.ts", import.meta.url);
const MIGRATION_PATH = new URL(
  "../../migrations/20261220030000_staff_universal_search.sql",
  import.meta.url,
);

Deno.test("index.ts handles universal_search for active Admin/Committee only and calls staff_universal_search", async () => {
  const indexSource = await Deno.readTextFile(INDEX_PATH);
  const startIdx = indexSource.indexOf('case "universal_search":');
  assert.notEqual(startIdx, -1, 'Missing case "universal_search": in index.ts');
  const nextCaseIdx = indexSource.indexOf(
    'case "list_committee_activity_logs":',
    startIdx,
  );
  assert.notEqual(
    nextCaseIdx,
    -1,
    'Missing case "list_committee_activity_logs": after universal_search',
  );
  const block = indexSource.slice(startIdx, nextCaseIdx);

  assert.equal(
    block.includes("!callerUser?.id") &&
      block.includes("!caller.is_active") &&
      block.includes('!isAdmin && caller.role !== "committee"'),
    true,
    "universal_search must allow active admin or committee callers only",
  );
  assert.equal(
    block.includes("403"),
    true,
    "universal_search must return HTTP 403 for unauthorized callers",
  );
  assert.equal(
    block.includes('"staff_universal_search"'),
    true,
    "universal_search must invoke staff_universal_search RPC",
  );
  assert.equal(
    block.includes("sanitizeUniversalSearchFilters"),
    true,
    "universal_search must sanitize filter payload before calling RPC",
  );
  assert.equal(
    /\bpin\b/i.test(block),
    false,
    "universal_search handler must never reference pin",
  );
});

Deno.test("migration 20261220030000 enforces security definer, service_role grants, both views, all key filters, and excludes houses.pin", async () => {
  const sql = await Deno.readTextFile(MIGRATION_PATH);

  assert.equal(
    sql.includes("create or replace function public.staff_universal_search("),
    true,
    "Missing public.staff_universal_search function",
  );
  assert.equal(
    sql.includes("security definer"),
    true,
    "staff_universal_search must be security definer",
  );
  assert.equal(
    sql.includes("set search_path = ''"),
    true,
    "staff_universal_search must set empty search_path",
  );
  assert.equal(
    sql.includes("revoke all on function public.staff_universal_search(uuid, jsonb)"),
    true,
    "Must revoke execute from public, anon, authenticated",
  );
  assert.equal(
    sql.includes("grant execute on function public.staff_universal_search(uuid, jsonb)"),
    true,
    "Must grant execute to service_role",
  );

  // Both views
  assert.equal(sql.includes("'households'"), true, "Must support households view");
  assert.equal(sql.includes("'members'"), true, "Must support members view");

  // Key household filters
  for (const field of [
    "house_type",
    "ration_card_type",
    "father_alive",
    "mahall_ward_number",
    "locality",
  ]) {
    assert.equal(
      sql.includes(field),
      true,
      `Missing household filter field: ${field}`,
    );
  }

  // Key member filters
  for (const field of [
    "relation",
    "education",
    "education_status",
    "occupation",
    "unmarried_after_30",
    "has_kidney_disease",
    "has_disability_over_40_percent",
    "is_orphan_under_18",
    "interested_in_blood_donation",
    "wants_competitive_exam_training",
  ]) {
    assert.equal(
      sql.includes(field),
      true,
      `Missing member filter field: ${field}`,
    );
  }

  // Extract function body before verification block to check secrets and pg_catalog keywords
  const fnStart = sql.indexOf("create or replace function public.staff_universal_search");
  const verifyStart = sql.indexOf("do $verify$");
  assert.notEqual(fnStart, -1);
  assert.notEqual(verifyStart, -1);
  const fnBody = sql.slice(fnStart, verifyStart);

  assert.equal(
    /\bh\.pin\b/i.test(fnBody) || /\bhouses\.pin\b/i.test(fnBody),
    false,
    "staff_universal_search must never reference h.pin or houses.pin",
  );
  assert.equal(
    /\bauth\.users\b/i.test(fnBody),
    false,
    "staff_universal_search must never reference auth.users",
  );
  assert.equal(
    /\bpg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(fnBody),
    false,
    "Must not qualify SQL keywords greatest/least/position with pg_catalog",
  );
});
