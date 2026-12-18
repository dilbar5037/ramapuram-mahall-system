// manage-committee-members/head_transfer.test.ts
// Focused unit & security tests for staff authorization and transfer_household_head.

import assert from "node:assert/strict";
import {
  ALLOWED_EDUCATION_STATUSES,
  ALLOWED_OCCUPATION_PRESETS,
  DESIGNATION_ERROR_CODES,
  HEAD_TRANSFER_ERROR_CODES,
  type AdminClientForHeadTransfer,
  type RpcErrorLike,
  type StaffCallerRow,
  applyStaffOccupationUpdateRules,
  handleTransferHouseholdHeadAction,
  isBlankOrNilEducation,
  isBlankOrNilOccupation,
  mapDesignationRpcError,
  mapLegacyMemberInsertRpcError,
  mapStaffMemberDeleteRpcError,
  normalizeEducationTextValue,
  normalizeOccupationTextValue,
  parseOptionalEducationStatus,
  parseOptionalOccupationDetails,
  resolveAuthorizedStaffCaller,
  validateAndSanitizeLegacyMemberPayload,
} from "./head_transfer.ts";

const VALID_HOUSE_ID = "11111111-1111-4111-8111-111111111111";
const VALID_OLD_HEAD_ID = "22222222-2222-4222-8222-222222222222";
const VALID_NEW_HEAD_ID = "33333333-3333-4333-8333-333333333333";
const ADMIN_USER_ID = "44444444-4444-4444-8444-444444444444";
const COMMITTEE_USER_ID = "55555555-5555-4555-8555-555555555555";

function jsonOk(
  body: unknown,
  status = 200,
  additionalHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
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
      "Content-Type": "application/json",
      ...additionalHeaders,
    },
  });
}

interface MockHarnessOptions {
  jwtUser?: { id: string; email?: string } | null;
  authErr?: { message?: string } | null;
  throwAuth?: boolean;
  callerRow?: StaffCallerRow | Record<string, unknown> | null;
  callerErr?: { message?: string } | null;
  throwCallerQuery?: boolean;
  rpcHandler?: (
    fn: string,
    params?: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: RpcErrorLike | null }>;
}

function createMockAdminClient(
  opts: MockHarnessOptions,
): AdminClientForHeadTransfer {
  return {
    auth: {
      async getUser(_jwt: string) {
        if (opts.throwAuth) {
          throw new Error("internal auth connection reset: host=10.0.0.5");
        }
        return {
          data: { user: opts.jwtUser ?? null },
          error: opts.authErr ?? null,
        };
      },
    },
    from(_table: string) {
      return {
        select(_columns?: string) {
          return {
            eq(_column: string, _value: unknown) {
              return {
                async maybeSingle<T>() {
                  if (opts.throwCallerQuery) {
                    throw new Error("pg_catalog.committee_members timeout");
                  }
                  return {
                    data: (opts.callerRow ?? null) as T | null,
                    error: opts.callerErr ?? null,
                  };
                },
              };
            },
          };
        },
      };
    },
    async rpc(fn: string, params?: Record<string, unknown>) {
      if (opts.rpcHandler) {
        return await opts.rpcHandler(fn, params);
      }
      return { data: null, error: null };
    },
  };
}

function validBody(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    action: "transfer_household_head",
    house_id: VALID_HOUSE_ID,
    previous_head_member_id: VALID_OLD_HEAD_ID,
    new_head_member_id: VALID_NEW_HEAD_ID,
    previous_head_new_relation: "Father",
    expected_previous_head_row_version: 2,
    expected_new_head_row_version: 3,
    expected_details_row_version: 5,
    transfer_reason: "Head passed away",
    ...overrides,
  };
}

Deno.test("resolveAuthorizedStaffCaller rejects missing or invalid JWTs with 401", async () => {
  const client = createMockAdminClient({
    jwtUser: { id: ADMIN_USER_ID },
    callerRow: {
      id: "cm-1",
      name: "Admin",
      phone_number: "9876543210",
      role: "admin",
      is_active: true,
      user_id: ADMIN_USER_ID,
    },
  });

  // Missing Authorization header
  const noHeader = await resolveAuthorizedStaffCaller(
    client,
    new Request("https://example.test", { method: "POST" }),
    jsonErr,
  );
  assert.equal(noHeader.ok, false);
  if (!noHeader.ok) {
    assert.equal(noHeader.response.status, 401);
  }

  // Non-Bearer scheme
  const badScheme = await resolveAuthorizedStaffCaller(
    client,
    new Request("https://example.test", {
      method: "POST",
      headers: { Authorization: "Basic abc" },
    }),
    jsonErr,
  );
  assert.equal(badScheme.ok, false);
  if (!badScheme.ok) {
    assert.equal(badScheme.response.status, 401);
  }

  // auth.getUser returns error
  const invalidJwt = await resolveAuthorizedStaffCaller(
    createMockAdminClient({ jwtUser: null, authErr: { message: "bad jwt" } }),
    new Request("https://example.test", {
      method: "POST",
      headers: { Authorization: "Bearer expired.jwt" },
    }),
    jsonErr,
  );
  assert.equal(invalidJwt.ok, false);
  if (!invalidJwt.ok) {
    assert.equal(invalidJwt.response.status, 401);
  }

  // auth.getUser throws transport exception without leaking internals
  const thrownAuth = await resolveAuthorizedStaffCaller(
    createMockAdminClient({ throwAuth: true }),
    new Request("https://example.test", {
      method: "POST",
      headers: { Authorization: "Bearer some.jwt" },
    }),
    jsonErr,
  );
  assert.equal(thrownAuth.ok, false);
  if (!thrownAuth.ok) {
    assert.equal(thrownAuth.response.status, 401);
    const body = await thrownAuth.response.json();
    assert.equal(body.error, "Unauthorized");
  }
});

Deno.test("resolveAuthorizedStaffCaller rejects non-staff, deactivated staff, and unauthorized roles with 403", async () => {
  const req = () =>
    new Request("https://example.test", {
      method: "POST",
      headers: { Authorization: "Bearer valid.jwt" },
    });

  // Not found in committee_members (e.g. household account token)
  const nonStaff = await resolveAuthorizedStaffCaller(
    createMockAdminClient({ jwtUser: { id: ADMIN_USER_ID }, callerRow: null }),
    req(),
    jsonErr,
  );
  assert.equal(nonStaff.ok, false);
  if (!nonStaff.ok) {
    assert.equal(nonStaff.response.status, 403);
  }

  // Inactive committee member
  const inactive = await resolveAuthorizedStaffCaller(
    createMockAdminClient({
      jwtUser: { id: ADMIN_USER_ID },
      callerRow: {
        id: "cm-inactive",
        name: "Inactive",
        phone_number: "9876543211",
        role: "committee",
        is_active: false,
        user_id: ADMIN_USER_ID,
      },
    }),
    req(),
    jsonErr,
  );
  assert.equal(inactive.ok, false);
  if (!inactive.ok) {
    assert.equal(inactive.response.status, 403);
  }

  // Invalid/non-staff role
  const badRole = await resolveAuthorizedStaffCaller(
    createMockAdminClient({
      jwtUser: { id: ADMIN_USER_ID },
      callerRow: {
        id: "cm-badrole",
        name: "Guest",
        phone_number: "9876543212",
        role: "household",
        is_active: true,
        user_id: ADMIN_USER_ID,
      },
    }),
    req(),
    jsonErr,
  );
  assert.equal(badRole.ok, false);
  if (!badRole.ok) {
    assert.equal(badRole.response.status, 403);
  }
});

Deno.test("transfer_household_head allows verified Admin and Committee calls and passes JWT identity to RPC", async () => {
  for (const actor of [
    { id: ADMIN_USER_ID, role: "admin" as const },
    { id: COMMITTEE_USER_ID, role: "committee" as const },
  ]) {
    let capturedFn = "";
    let capturedParams: Record<string, unknown> | undefined;

    const callerRow: StaffCallerRow = {
      id: `cm-${actor.role}`,
      name: `Staff ${actor.role}`,
      phone_number: "9876543210",
      role: actor.role,
      is_active: true,
      user_id: actor.id,
    };

    const client = createMockAdminClient({
      jwtUser: { id: actor.id },
      callerRow,
      rpcHandler: async (fn, params) => {
        capturedFn = fn;
        capturedParams = params;
        return {
          data: {
            success: true,
            audit_id: "66666666-6666-4666-8666-666666666666",
            previous_head: {
              id: VALID_OLD_HEAD_ID,
              relation: "Father",
              row_version: 3,
            },
            new_head: {
              id: VALID_NEW_HEAD_ID,
              relation: "Head",
              row_version: 4,
            },
            details: {
              id: "77777777-7777-4777-8777-777777777777",
              head_name: "Imran",
              expected_member_count: null,
              row_version: 6,
            },
            household: {
              id: VALID_HOUSE_ID,
              status: "approved",
              is_approved: true,
            },
            household_status: "approved",
            previous_status: "approved",
            is_approved: true,
            transitioned_to_pending: false,
            completeness: {
              has_head_member: true,
              head_member_count: 1,
              head_member_id: VALID_NEW_HEAD_ID,
              head_name_matches: true,
            },
          },
          error: null,
        };
      },
    });

    const auth = await resolveAuthorizedStaffCaller(
      client,
      new Request("https://example.test", {
        method: "POST",
        headers: { Authorization: "Bearer staff.jwt" },
      }),
      jsonErr,
    );
    assert.equal(auth.ok, true);
    if (!auth.ok) continue;

    const res = await handleTransferHouseholdHeadAction(
      client,
      auth.caller,
      auth.callerUser,
      validBody({
        house_id: ` ${VALID_HOUSE_ID} `,
        previous_head_new_relation: " Father ",
        transfer_reason: " Head passed away ",
      }),
      { jsonOk, jsonErr },
    );

    assert.equal(res.status, 200);
    assert.equal(capturedFn, "staff_transfer_household_head");
    assert.deepEqual(capturedParams, {
      p_staff_user_id: actor.id,
      p_house_id: VALID_HOUSE_ID,
      p_previous_head_member_id: VALID_OLD_HEAD_ID,
      p_new_head_member_id: VALID_NEW_HEAD_ID,
      p_previous_head_new_relation: "Father",
      p_expected_previous_head_row_version: 2,
      p_expected_new_head_row_version: 3,
      p_expected_details_row_version: 5,
      p_transfer_reason: "Head passed away",
    });

    const data = await res.json();
    assert.equal(data.success, true);
    assert.equal(data.new_head.id, VALID_NEW_HEAD_ID);
    assert.equal(data.new_head.relation, "Head");
    assert.equal(data.previous_head.relation, "Father");
    assert.equal(data.details.expected_member_count, null);
    assert.equal(data.household.status, "approved");
  }
});

Deno.test("transfer_household_head validates IDs, relationships, row versions, and blocks forged actor fields", async () => {
  let rpcCalls = 0;
  const adminCaller: StaffCallerRow = {
    id: "cm-admin",
    name: "Admin",
    phone_number: "9876543210",
    role: "admin",
    is_active: true,
    user_id: ADMIN_USER_ID,
  };
  const client = createMockAdminClient({
    rpcHandler: async () => {
      rpcCalls += 1;
      return { data: null, error: null };
    },
  });

  const invalidCases: Array<Record<string, unknown>> = [
    validBody({ staff_user_id: COMMITTEE_USER_ID }),
    validBody({ p_staff_user_id: COMMITTEE_USER_ID }),
    validBody({ actor_role: "admin" }),
    validBody({ house_id: "not-a-uuid" }),
    validBody({ previous_head_member_id: "bad-id" }),
    validBody({ new_head_member_id: "bad-id" }),
    validBody({ new_head_member_id: VALID_OLD_HEAD_ID }),
    validBody({ previous_head_new_relation: "" }),
    validBody({ previous_head_new_relation: "   " }),
    validBody({ previous_head_new_relation: "Head" }),
    validBody({ previous_head_new_relation: "  heAd " }),
    validBody({ previous_head_new_relation: "hea" }),
    validBody({ previous_head_new_relation: " HeA " }),
    validBody({ previous_head_new_relation: "x".repeat(81) }),
    validBody({ expected_previous_head_row_version: 0 }),
    validBody({ expected_previous_head_row_version: "2" }),
    validBody({ expected_new_head_row_version: 1.5 }),
    validBody({ expected_details_row_version: 0 }),
    validBody({ transfer_reason: "y".repeat(301) }),
    validBody({ transfer_reason: 123 }),
  ];

  for (const invalidPayload of invalidCases) {
    const res = await handleTransferHouseholdHeadAction(
      client,
      adminCaller,
      { id: ADMIN_USER_ID },
      invalidPayload,
      { jsonOk, jsonErr },
    );
    assert.equal(res.status, 400);
    const json = await res.json();
    assert.equal(json.code, HEAD_TRANSFER_ERROR_CODES.invalidRequest);
  }
  assert.equal(rpcCalls, 0);
});

Deno.test("transfer_household_head maps stale conflicts and RPC errors safely without leaking SQL internals", async () => {
  const adminCaller: StaffCallerRow = {
    id: "cm-admin",
    name: "Admin",
    phone_number: "9876543210",
    role: "admin",
    is_active: true,
    user_id: ADMIN_USER_ID,
  };

  // Stale row version (40001)
  const staleRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: {
          code: "40001",
          message: "Current Household Head record changed elsewhere",
        },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(staleRes.status, 409);
  const staleBody = await staleRes.json();
  assert.equal(staleBody.conflict, true);
  assert.equal(staleBody.retryable, false);
  assert.equal(staleBody.code, HEAD_TRANSFER_ERROR_CODES.staleVersion);

  // Deadlock / temporary contention (40P01)
  const contentionRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: { code: "40P01", message: "deadlock detected on relation public.members" },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(contentionRes.status, 409);
  const contentionBody = await contentionRes.json();
  assert.equal(contentionBody.retryable, true);
  assert.equal(contentionBody.code, HEAD_TRANSFER_ERROR_CODES.temporaryContention);
  assert.equal(String(contentionBody.error).includes("public.members"), false);

  // Business P0004 (gender missing)
  const genderRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: {
          code: "P0004",
          message:
            "Selected successor member must have a valid gender (Male, Female, or Other) before becoming Household Head.",
        },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(genderRes.status, 409);
  const genderBody = await genderRes.json();
  assert.equal(genderBody.code, HEAD_TRANSFER_ERROR_CODES.invalidSuccessorGender);

  // Internal DB error (XX000) must NOT leak raw SQL/table details
  const internalErrRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: {
          code: "XX000",
          message:
            'DETAIL: Key (house_id)=(111) violates constraint "secret_idx" on table "public.members"',
        },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(internalErrRes.status, 500);
  const internalBody = await internalErrRes.json();
  assert.equal(internalBody.code, HEAD_TRANSFER_ERROR_CODES.transferFailed);
  assert.equal(internalBody.error, "Failed to transfer Household Head. Please try again.");
  assert.equal(String(internalBody.error).includes("secret_idx"), false);

  // Thrown transport exception must return safe 500 without leaking error string
  const thrownRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => {
        throw new Error("postgresql://postgres:secret@db.internal:5432/postgres");
      },
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(thrownRes.status, 500);
  const thrownBody = await thrownRes.json();
  assert.equal(thrownBody.code, HEAD_TRANSFER_ERROR_CODES.transferFailed);
  assert.equal(String(thrownBody.error).includes("postgres"), false);
});

Deno.test("transfer_household_head maps 23514, P0004 ward/locality/age/status/cardinality, and P0001 trigger errors safely", async () => {
  const adminCaller: StaffCallerRow = {
    id: "cm-admin",
    name: "Admin",
    phone_number: "9876543210",
    role: "admin",
    is_active: true,
    user_id: ADMIN_USER_ID,
  };

  const cases: Array<{
    rpcError: { code: string; message: string };
    expectedStatus: number;
    expectedCode: string;
    expectedMessagePart: string;
  }> = [
    {
      rpcError: {
        code: "23514",
        message: "Head transfer did not satisfy household completeness invariants",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.completenessInvariantFailed,
      expectedMessagePart: "completeness",
    },
    {
      rpcError: {
        code: "P0004",
        message:
          "Stored household ward conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.wardConflict,
      expectedMessagePart: "Reconcile household ward",
    },
    {
      rpcError: {
        code: "P0004",
        message:
          "Stored household locality conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.localityConflict,
      expectedMessagePart: "Reconcile household locality",
    },
    {
      rpcError: {
        code: "P0004",
        message:
          "Current Household Head has a future date of birth. Update the member record before transferring Household Head.",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.invalidMemberAgeOrDob,
      expectedMessagePart: "age or date of birth",
    },
    {
      rpcError: {
        code: "P0004",
        message:
          "Household status and approval state are inconsistent (approved / false). Reconcile household status before transferring Household Head.",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.statusInconsistency,
      expectedMessagePart: "inconsistent",
    },
    {
      rpcError: {
        code: "P0004",
        message: "Exactly one household details record is required",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.multipleDetailsRecords,
      expectedMessagePart: "Multiple household details",
    },
    {
      rpcError: {
        code: "P0001",
        message: "Submitted ward (2) does not match official house ward (1)",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.wardConflict,
      expectedMessagePart: "Reconcile household ward",
    },
    {
      rpcError: {
        code: "P0001",
        message: "Submitted locality (Old) does not match official house locality (New)",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.localityConflict,
      expectedMessagePart: "Reconcile household locality",
    },
    {
      rpcError: {
        code: "P0001",
        message: "Age must be a whole number from 0 to 130",
      },
      expectedStatus: 409,
      expectedCode: HEAD_TRANSFER_ERROR_CODES.invalidMemberAgeOrDob,
      expectedMessagePart: "age or date of birth",
    },
  ];

  for (const c of cases) {
    const res = await handleTransferHouseholdHeadAction(
      createMockAdminClient({
        rpcHandler: async () => ({ data: null, error: c.rpcError }),
      }),
      adminCaller,
      { id: ADMIN_USER_ID },
      validBody(),
      { jsonOk, jsonErr },
    );
    assert.equal(res.status, c.expectedStatus);
    const body = await res.json();
    assert.equal(body.code, c.expectedCode);
    assert.equal(String(body.error).includes(c.expectedMessagePart), true);
    assert.equal(String(body.error).includes("Submitted ward (2)"), false);
  }

  // Broad substring trap check: P0004 with "forward" must NOT misclassify as ward conflict
  const forwardRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: { code: "P0004", message: "Cannot move forward with pending state" },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(forwardRes.status, 409);
  const forwardBody = await forwardRes.json();
  assert.equal(forwardBody.code, HEAD_TRANSFER_ERROR_CODES.preconditionFailed);
});

Deno.test("manage-committee-members/index.ts wires resolveAuthorizedStaffCaller and transfer_household_head cleanly", async () => {
  const source = await Deno.readTextFile(
    new URL("./index.ts", import.meta.url),
  );
  assert.equal(source.includes("resolveAuthorizedStaffCaller"), true);
  assert.equal(source.includes('case "transfer_household_head":'), true);
  assert.equal(source.includes("handleTransferHouseholdHeadAction"), true);
});

Deno.test("transfer_household_head supports initial first-Head designation when prior Head params are null/omitted and validates partial prior params", async () => {
  for (const actor of [
    { id: ADMIN_USER_ID, role: "admin" as const },
    { id: COMMITTEE_USER_ID, role: "committee" as const },
  ]) {
    let capturedParams: Record<string, unknown> | undefined;
    const callerRow: StaffCallerRow = {
      id: `cm-${actor.role}`,
      name: `Staff ${actor.role}`,
      phone_number: "9876543210",
      role: actor.role,
      is_active: true,
      user_id: actor.id,
    };

    const client = createMockAdminClient({
      jwtUser: { id: actor.id },
      callerRow,
      rpcHandler: async (_fn, params) => {
        capturedParams = params;
        return {
          data: {
            success: true,
            operation_type: "initial_designation",
            audit_id: "66666666-6666-4666-8666-666666666667",
            previous_head: null,
            new_head: { id: VALID_NEW_HEAD_ID, relation: "Head", row_version: 2 },
            details: { id: "d-1", head_name: "Imran", expected_member_count: 3, row_version: 5 },
          },
          error: null,
        };
      },
    });

    const firstHeadBody = {
      action: "transfer_household_head",
      house_id: VALID_HOUSE_ID,
      new_head_member_id: VALID_NEW_HEAD_ID,
      expected_new_head_row_version: 1,
      expected_details_row_version: 4,
    };

    const res = await handleTransferHouseholdHeadAction(
      client,
      callerRow,
      { id: actor.id },
      firstHeadBody,
      { jsonOk, jsonErr },
    );
    assert.equal(res.status, 200);
    assert.equal(capturedParams?.p_previous_head_member_id, null);
    assert.equal(capturedParams?.p_previous_head_new_relation, null);
    assert.equal(capturedParams?.p_expected_previous_head_row_version, null);
    assert.equal(capturedParams?.p_new_head_member_id, VALID_NEW_HEAD_ID);
    const body = await res.json();
    assert.equal(body.operation_type, "initial_designation");
    assert.equal(body.previous_head, null);
  }

  // Half-specified previous Head fields must fail cleanly with HTTP 400
  const adminCaller: StaffCallerRow = {
    id: "cm-admin",
    name: "Admin",
    phone_number: "9876543210",
    role: "admin",
    is_active: true,
    user_id: ADMIN_USER_ID,
  };
  let rpcCalled = false;
  for (const broken of [
    { previous_head_member_id: VALID_OLD_HEAD_ID },
    { previous_head_new_relation: "Father" },
    { expected_previous_head_row_version: 2 },
    { previous_head_member_id: VALID_OLD_HEAD_ID, expected_previous_head_row_version: 2 },
  ]) {
    const res = await handleTransferHouseholdHeadAction(
      createMockAdminClient({
        rpcHandler: async () => {
          rpcCalled = true;
          return { data: null, error: null };
        },
      }),
      adminCaller,
      { id: ADMIN_USER_ID },
      {
        action: "transfer_household_head",
        house_id: VALID_HOUSE_ID,
        new_head_member_id: VALID_NEW_HEAD_ID,
        expected_new_head_row_version: 3,
        ...broken,
      },
      { jsonOk, jsonErr },
    );
    assert.equal(res.status, 400);
    assert.equal(rpcCalled, false);
  }

  // Maps ambiguous legacy 'hea' and unresolved single 'hea' errors cleanly without SQL leaks
  for (const [msg, expectedCode] of [
    [
      'Multiple members have ambiguous incomplete legacy "hea" relationships in this household. Update those members before setting the Household Head.',
      HEAD_TRANSFER_ERROR_CODES.ambiguousLegacyHead,
    ],
    [
      'Legacy incomplete Head ("hea") record exists for this household. Specify their new family relationship or set that member as Household Head.',
      HEAD_TRANSFER_ERROR_CODES.legacyHeadNeedsResolution,
    ],
    [
      'This household has both a Household Head and unresolved incomplete legacy "hea" relationship(s). Update or remove the "hea" member records before transferring Household Head.',
      HEAD_TRANSFER_ERROR_CODES.ambiguousLegacyHead,
    ],
  ]) {
    const res = await handleTransferHouseholdHeadAction(
      createMockAdminClient({
        rpcHandler: async () => ({
          data: null,
          error: { code: "P0004", message: msg },
        }),
      }),
      adminCaller,
      { id: ADMIN_USER_ID },
      validBody(),
      { jsonOk, jsonErr },
    );
    assert.equal(res.status, 409);
    const body = await res.json();
    assert.equal(body.code, expectedCode);
    assert.equal(body.conflict, true);
  }

  // Maps SQLSTATE 22023 'hea' previous-head error cleanly
  const heaPrevRes = await handleTransferHouseholdHeadAction(
    createMockAdminClient({
      rpcHandler: async () => ({
        data: null,
        error: {
          code: "22023",
          message:
            'Previous Household Head relationship cannot be incomplete value "hea". Enter a full family relationship.',
        },
      }),
    }),
    adminCaller,
    { id: ADMIN_USER_ID },
    validBody(),
    { jsonOk, jsonErr },
  );
  assert.equal(heaPrevRes.status, 400);
  const heaPrevBody = await heaPrevRes.json();
  assert.equal(heaPrevBody.code, HEAD_TRANSFER_ERROR_CODES.invalidRequest);
});

Deno.test("validateAndSanitizeLegacyMemberPayload rejects 'hea' for legacy family members and allows valid values", () => {
  for (const invalidRel of ["hea", "Hea", " hea ", "Head", "head", ""]) {
    const res = validateAndSanitizeLegacyMemberPayload(
      {
        full_name: "Bilal",
        gender: "Male",
        relation: invalidRel,
      },
      { requireHead: false },
    );
    assert.equal(res.ok, false);
  }

  const validFamily = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Bilal",
      gender: "Male",
      relation: " Son ",
    },
    { requireHead: false },
  );
  assert.equal(validFamily.ok, true);
  if (validFamily.ok) {
    assert.equal(validFamily.payload.relation, "Son");
  }

  const validHead = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Sulaiman",
      gender: "Male",
      relation: "head",
    },
    { requireHead: true },
  );
  assert.equal(validHead.ok, true);
  if (validHead.ok) {
    assert.equal(validHead.payload.relation, "Head");
  }
});

Deno.test("mapDesignationRpcError maps legacy 'hea' P0004 and 23514 completeness errors to 409 conflict without leaking SQL", async () => {
  const heaRes = mapDesignationRpcError(
    {
      code: "P0004",
      message: 'Legacy incomplete Head ("hea") record exists for this household',
    },
    jsonErr,
  );
  assert.equal(heaRes.status, 409);
  const heaBody = await heaRes.json();
  assert.equal(heaBody.code, DESIGNATION_ERROR_CODES.legacyHeadNeedsResolution);
  assert.equal(heaBody.conflict, true);

  const compRes = mapDesignationRpcError(
    {
      code: "23514",
      message: "Head designation did not satisfy household completeness invariants",
    },
    jsonErr,
  );
  assert.equal(compRes.status, 409);
  const compBody = await compRes.json();
  assert.equal(compBody.code, DESIGNATION_ERROR_CODES.householdIneligible);
  assert.equal(compBody.conflict, true);

  const headExistsRes = mapDesignationRpcError(
    {
      code: "23505",
      message: "A different Household Head record already exists",
    },
    jsonErr,
  );
  assert.equal(headExistsRes.status, 409);
  assert.equal((await headExistsRes.json()).code, DESIGNATION_ERROR_CODES.headExists);

  const unknownRes = mapDesignationRpcError(
    {
      code: "XX000",
      message: 'DETAIL: secret relation "public.members"',
    },
    jsonErr,
  );
  assert.equal(unknownRes.status, 500);
  const unknownBody = await unknownRes.json();
  assert.equal(unknownBody.code, "UNKNOWN_DESIGNATION_ERROR");
  assert.equal(String(unknownBody.error).includes("public.members"), false);
});

Deno.test("mapLegacyMemberInsertRpcError maps legacy 'hea' Head conflict (409) and invalid 'hea' relation (400) safely", async () => {
  const headHeaConflict = mapLegacyMemberInsertRpcError(
    "add_legacy_approved_head",
    VALID_HOUSE_ID,
    true,
    {
      code: "P0004",
      message:
        'Legacy incomplete Head ("hea") record exists for this household. Resolve or designate that member instead of adding another Household Head.',
    },
    jsonErr,
  );
  assert.equal(headHeaConflict.status, 409);
  const headHeaBody = await headHeaConflict.json();
  assert.equal(headHeaBody.code, DESIGNATION_ERROR_CODES.legacyHeadNeedsResolution);
  assert.equal(headHeaBody.conflict, true);

  const familyHeaBad = mapLegacyMemberInsertRpcError(
    "add_legacy_approved_family_member",
    VALID_HOUSE_ID,
    false,
    {
      code: "22023",
      message:
        'Relation cannot be incomplete value "hea". Enter a full family relationship instead.',
    },
    jsonErr,
  );
  assert.equal(familyHeaBad.status, 400);
  assert.equal(
    String((await familyHeaBad.json()).error).includes('"hea"'),
    true,
  );

  const rawConstraintLeak = mapLegacyMemberInsertRpcError(
    "add_legacy_approved_family_member",
    VALID_HOUSE_ID,
    false,
    {
      code: "23514",
      message: 'new row for relation "members" violates check constraint "secret_chk"',
    },
    jsonErr,
  );
  assert.equal(rawConstraintLeak.status, 400);
  const leakBody = await rawConstraintLeak.json();
  assert.equal(String(leakBody.error).includes("secret_chk"), false);
});

Deno.test("manage-committee-members index.ts wires update_member securely while keeping save_member read-only", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  assert.equal(indexSource.includes('case "save_member":'), true);
  assert.equal(indexSource.includes('case "update_member":'), true);
  assert.equal(indexSource.includes('"staff_update_member_safely"'), true);
  assert.equal(indexSource.includes("sanitizeStaffMemberUpdates"), true);
  assert.equal(indexSource.includes("mapStaffMemberUpdateRpcError"), true);
  assert.equal(indexSource.includes("ALLOWED_UPDATE_MEMBER_TOP_KEYS"), true);
  assert.equal(
    indexSource.includes('lower === "hea"') &&
      indexSource.includes('lower === "head" ? "Head" : parsed.value'),
    true,
  );
  assert.equal(indexSource.includes("save_member | update_member | delete_member | export_backup"), true);
});

Deno.test("migration 20261211000000 preserves service_role-only staff member edit RPC and clears head_name on demotion", () => {
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261211000000_unlock_head_relation_and_staff_member_edit.sql",
      import.meta.url,
    ),
  );
  assert.equal(
    migrationSql.includes("public.apply_member_update_internal"),
    true,
  );
  assert.equal(
    migrationSql.includes("from public, anon, authenticated, service_role;"),
    true,
  );
  assert.equal(
    migrationSql.includes("grant execute on function public.staff_update_member_safely(\n  uuid, uuid, uuid, bigint, jsonb\n) to service_role;"),
    true,
  );
  assert.equal(migrationSql.includes("set head_name = null"), true);
  assert.equal(migrationSql.includes("expected_member_count"), true);
});

Deno.test("LOCALITIES_BY_WARD and migration 20261211180000 include new Ward 1, Ward 3, and Ward 4 localities cleanly per (ward, locality) pair", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261211180000_add_ward_localities.sql",
      import.meta.url,
    ),
  );

  // Extract LOCALITIES_BY_WARD object literal safely without running index.ts
  const match = indexSource.match(
    /const LOCALITIES_BY_WARD:\s*Record<string,\s*readonly string\[]>\s*=\s*(\{[\s\S]*?\n\});/,
  );
  assert.ok(match, "LOCALITIES_BY_WARD definition must exist in index.ts");
  const localitiesByWard = JSON.parse(
    match![1].replace(/,(\s*[}\]])/g, "$1"),
  ) as Record<string, string[]>;

  assert.equal(localitiesByWard["1"].includes("Konganpara"), true);
  assert.equal(localitiesByWard["1"].includes("Urunian Kulambu"), true);
  assert.equal(localitiesByWard["2"].includes("Konganpara"), true);
  assert.equal(localitiesByWard["3"].includes("Chovvana"), true);
  assert.equal(localitiesByWard["3"].includes("Karinchapadi"), false);
  assert.equal(localitiesByWard["4"].includes("Karinchapadi"), true);
  assert.equal(localitiesByWard["4"].includes("Chovvana"), true);

  // Zero duplicate locality names within any individual ward
  for (const [ward, list] of Object.entries(localitiesByWard)) {
    assert.equal(
      new Set(list).size,
      list.length,
      `Duplicate locality found inside Ward ${ward}`,
    );
  }

  for (const pair of [
    "('1', 'Konganpara')",
    "('1', 'Urunian Kulambu')",
    "('3', 'Chovvana')",
    "('4', 'Karinchapadi')",
    "('4', 'Chovvana')",
  ]) {
    assert.equal(
      migrationSql.includes(pair),
      true,
      `Migration must include ${pair}`,
    );
  }
});

Deno.test("Education and education_status helpers validate options and clear status on blank or NIL education", () => {
  assert.deepEqual([...ALLOWED_EDUCATION_STATUSES], [
    "Currently Studying",
    "Completed / Passed Out",
  ]);
  assert.equal(isBlankOrNilEducation(null), true);
  assert.equal(isBlankOrNilEducation("   "), true);
  assert.equal(isBlankOrNilEducation("nil"), true);
  assert.equal(isBlankOrNilEducation("NIL"), true);
  assert.equal(isBlankOrNilEducation("Degree"), false);

  assert.deepEqual(normalizeEducationTextValue(" nil "), {
    ok: true,
    value: "NIL",
  });
  assert.deepEqual(normalizeEducationTextValue("  B.Tech  "), {
    ok: true,
    value: "B.Tech",
  });

  assert.deepEqual(parseOptionalEducationStatus("Currently Studying"), {
    ok: true,
    value: "Currently Studying",
  });
  assert.deepEqual(parseOptionalEducationStatus("Completed / Passed Out"), {
    ok: true,
    value: "Completed / Passed Out",
  });
  assert.deepEqual(parseOptionalEducationStatus("  "), {
    ok: true,
    value: null,
  });
  assert.equal(parseOptionalEducationStatus("Dropped Out").ok, false);
  assert.equal(parseOptionalEducationStatus(123).ok, false);

  const validLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Amina",
      gender: "Female",
      relation: "Daughter",
      education: "Degree",
      education_status: "Currently Studying",
    },
    { requireHead: false },
  );
  assert.equal(validLegacy.ok, true);
  if (validLegacy.ok) {
    assert.equal(validLegacy.payload.education, "Degree");
    assert.equal(validLegacy.payload.education_status, "Currently Studying");
  }

  const nilLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Amina",
      gender: "Female",
      relation: "Daughter",
      education: "nil",
      education_status: "Currently Studying",
    },
    { requireHead: false },
  );
  assert.equal(nilLegacy.ok, true);
  if (nilLegacy.ok) {
    assert.equal(nilLegacy.payload.education, "NIL");
    assert.equal(nilLegacy.payload.education_status, null);
  }

  const omittedEduLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Amina",
      gender: "Female",
      relation: "Daughter",
      education_status: "Completed / Passed Out",
    },
    { requireHead: false },
  );
  assert.equal(omittedEduLegacy.ok, true);
  if (omittedEduLegacy.ok) {
    assert.equal(omittedEduLegacy.payload.education_status, null);
  }

  const invalidStatusLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Amina",
      gender: "Female",
      relation: "Daughter",
      education: "HSS",
      education_status: "Graduated",
    },
    { requireHead: false },
  );
  assert.equal(invalidStatusLegacy.ok, false);
});

Deno.test("index.ts and migration 20261211210000 preserve security contracts for education_status", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261211210000_add_education_dropdown_and_status.sql",
      import.meta.url,
    ),
  );

  assert.equal(
    indexSource.includes('"education_status",'),
    true,
  );
  assert.equal(
    indexSource.includes("education_status, occupation"),
    true,
  );
  assert.equal(
    migrationSql.includes("add column if not exists education_status text;"),
    true,
  );
  assert.equal(
    migrationSql.includes("members_education_status_check"),
    true,
  );
  assert.equal(
    migrationSql.includes("set search_path = ''"),
    true,
  );
  assert.equal(
    migrationSql.includes("grant execute on function public.autosave_member(uuid, uuid, boolean, bigint, jsonb)"),
    true,
  );
});

Deno.test("education_details and migration 20261213000000 validation, NIL clearing, and Others requirement work across legacy and staff contracts", () => {
  assert.deepEqual(normalizeEducationTextValue(" others "), {
    ok: true,
    value: "Others",
  });

  // Preset education accepts optional education_details up to 100 chars
  const degreeWithCourse = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid",
      gender: "Male",
      relation: "Son",
      education: "Degree",
      education_details: "  BCA  ",
      education_status: "Currently Studying",
    },
    { requireHead: false },
  );
  assert.equal(degreeWithCourse.ok, true);
  if (degreeWithCourse.ok) {
    assert.equal(degreeWithCourse.payload.education, "Degree");
    assert.equal(degreeWithCourse.payload.education_details, "BCA");
    assert.equal(degreeWithCourse.payload.education_status, "Currently Studying");
  }

  // Others requires non-empty education_details
  const othersMissingDetails = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid",
      gender: "Male",
      relation: "Son",
      education: "Others",
      education_details: "   ",
    },
    { requireHead: false },
  );
  assert.equal(othersMissingDetails.ok, false);

  const othersWithDetails = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid",
      gender: "Male",
      relation: "Son",
      education: "others",
      education_details: "SSLC",
    },
    { requireHead: false },
  );
  assert.equal(othersWithDetails.ok, true);
  if (othersWithDetails.ok) {
    assert.equal(othersWithDetails.payload.education, "Others");
    assert.equal(othersWithDetails.payload.education_details, "SSLC");
  }

  // NIL clears both education_details and education_status
  const nilClearsDetails = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid",
      gender: "Male",
      relation: "Son",
      education: "nil",
      education_details: "LKG",
      education_status: "Currently Studying",
    },
    { requireHead: false },
  );
  assert.equal(nilClearsDetails.ok, true);
  if (nilClearsDetails.ok) {
    assert.equal(nilClearsDetails.payload.education, "NIL");
    assert.equal(nilClearsDetails.payload.education_details, null);
    assert.equal(nilClearsDetails.payload.education_status, null);
  }

  // Over 100 chars rejected
  const tooLongDetails = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid",
      gender: "Male",
      relation: "Son",
      education: "PG",
      education_details: "A".repeat(101),
    },
    { requireHead: false },
  );
  assert.equal(tooLongDetails.ok, false);

  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261213000000_add_member_education_details.sql",
      import.meta.url,
    ),
  );

  assert.equal(indexSource.includes('"education_details",'), true);
  assert.equal(
    indexSource.includes("education, education_details, education_status, occupation"),
    true,
  );
  assert.equal(
    migrationSql.includes("add column if not exists education_details text;"),
    true,
  );
  assert.equal(
    migrationSql.includes("members_education_details_check"),
    true,
  );
  assert.equal(migrationSql.includes("set search_path = ''"), true);
});

Deno.test("occupation_details: student rule clears occupation & occupation_details", () => {
  const staffResult = applyStaffOccupationUpdateRules({
    education: "Degree",
    education_status: "Currently Studying",
    occupation: "Private",
    occupation_details: "Software Engineer",
  });
  assert.equal(staffResult.ok, true);
  if (staffResult.ok) {
    assert.equal(staffResult.updates.occupation, null);
    assert.equal(staffResult.updates.occupation_details, null);
  }

  const legacyResult = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Amina K",
      gender: "Female",
      relation: "Daughter",
      education: "Degree",
      education_status: "Currently Studying",
      occupation: "Private",
      occupation_details: "Software Engineer",
    },
    { requireHead: false },
  );
  assert.equal(legacyResult.ok, true);
  if (legacyResult.ok) {
    assert.equal(legacyResult.payload.occupation, null);
    assert.equal(legacyResult.payload.occupation_details, null);
  }
});

Deno.test("occupation_details: Semi-Government + details saves cleanly and legacy values survive", () => {
  assert.equal(ALLOWED_OCCUPATION_PRESETS.includes("Semi-Government"), true);

  const normalized = normalizeOccupationTextValue("  semi-government ");
  assert.equal(normalized.ok, true);
  if (normalized.ok) {
    assert.equal(normalized.value, "Semi-Government");
  }

  const legacyCustom = normalizeOccupationTextValue("  Teacher ");
  assert.equal(legacyCustom.ok, true);
  if (legacyCustom.ok) {
    assert.equal(legacyCustom.value, "Teacher");
  }

  const legacyResult = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid P",
      gender: "Male",
      relation: "Son",
      education: "Diploma",
      education_status: "Completed / Passed Out",
      occupation: "semi-government",
      occupation_details: "  KSEB Lineman  ",
    },
    { requireHead: false },
  );
  assert.equal(legacyResult.ok, true);
  if (legacyResult.ok) {
    assert.equal(legacyResult.payload.occupation, "Semi-Government");
    assert.equal(legacyResult.payload.occupation_details, "KSEB Lineman");
  }
});

Deno.test("occupation_details: Others requires details and NIL clears details", () => {
  const missingOthersStaff = applyStaffOccupationUpdateRules({
    occupation: "Others",
    occupation_details: null,
  });
  assert.equal(missingOthersStaff.ok, false);

  const missingOthersLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid P",
      gender: "Male",
      relation: "Son",
      occupation: "others",
    },
    { requireHead: false },
  );
  assert.equal(missingOthersLegacy.ok, false);

  assert.equal(isBlankOrNilOccupation(" nil "), true);
  const nilClearedStaff = applyStaffOccupationUpdateRules({
    occupation: "NIL",
    occupation_details: "Old job",
  });
  assert.equal(nilClearedStaff.ok, true);
  if (nilClearedStaff.ok) {
    assert.equal(nilClearedStaff.updates.occupation_details, null);
  }

  const nilClearedLegacy = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Rashid P",
      gender: "Male",
      relation: "Son",
      occupation: "nil",
      occupation_details: "Old job",
    },
    { requireHead: false },
  );
  assert.equal(nilClearedLegacy.ok, true);
  if (nilClearedLegacy.ok) {
    assert.equal(nilClearedLegacy.payload.occupation, "NIL");
    assert.equal(nilClearedLegacy.payload.occupation_details, null);
  }

  const overlong = parseOptionalOccupationDetails("x".repeat(101));
  assert.equal(overlong.ok, false);
});

Deno.test("occupation_details: Edge Function index.ts and 20261213120000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261213120000_add_member_occupation_details.sql",
      import.meta.url,
    ),
  );

  assert.equal(indexSource.includes('"occupation_details",'), true);
  assert.equal(
    indexSource.includes("occupation, occupation_details, madrasa_education"),
    true,
  );
  assert.equal(
    indexSource.includes("applyStaffOccupationUpdateRules(sanitized)"),
    true,
  );
  assert.equal(
    indexSource.includes("specify the occupation or job details"),
    true,
  );
  assert.equal(
    migrationSql.includes("add column if not exists occupation_details text;"),
    true,
  );
  assert.equal(
    migrationSql.includes("members_occupation_details_check"),
    true,
  );
  assert.equal(migrationSql.includes("set search_path = ''"), true);
});

Deno.test("head delete & replace: mapLegacyMemberInsertRpcError maps P0004 HEAD_ALREADY_EXISTS and mapStaffMemberDeleteRpcError maps delete errors safely", async () => {
  const headAlreadyExists = mapLegacyMemberInsertRpcError(
    "add_legacy_approved_head",
    VALID_HOUSE_ID,
    true,
    {
      code: "P0004",
      message:
        "HEAD_ALREADY_EXISTS: This household already has a designated Household Head member record.",
    },
    jsonErr,
  );
  assert.equal(headAlreadyExists.status, 409);
  const headAlreadyBody = await headAlreadyExists.json();
  assert.equal(headAlreadyBody.code, DESIGNATION_ERROR_CODES.headExists);
  assert.equal(headAlreadyBody.conflict, true);

  const forbidden = mapStaffMemberDeleteRpcError(
    { code: "42501", message: "Forbidden: secret internal schema detail" },
    jsonErr,
  );
  assert.equal(forbidden.status, 403);
  assert.equal(String((await forbidden.json()).error).includes("secret"), false);

  const notFound = mapStaffMemberDeleteRpcError(
    { code: "P0002", message: "Member not found: 123" },
    jsonErr,
  );
  assert.equal(notFound.status, 404);
  assert.equal((await notFound.json()).conflict, true);

  const stale = mapStaffMemberDeleteRpcError(
    { code: "40001", message: "Member record changed elsewhere" },
    jsonErr,
  );
  assert.equal(stale.status, 409);
  const staleBody = await stale.json();
  assert.equal(staleBody.conflict, true);
  assert.equal(staleBody.retryable, true);

  const singleNonHead = mapStaffMemberDeleteRpcError(
    {
      code: "P0004",
      message: "A submitted or approved household must retain at least one family member.",
    },
    jsonErr,
  );
  assert.equal(singleNonHead.status, 409);
  assert.equal((await singleNonHead.json()).conflict, true);

  const unknownErr = mapStaffMemberDeleteRpcError(
    { code: "XX000", message: 'DETAIL: table "public.members"' },
    jsonErr,
  );
  assert.equal(unknownErr.status, 500);
  assert.equal(String((await unknownErr.json()).error).includes("public.members"), false);
});

Deno.test("head delete & replace: Edge Function index.ts and 20261214000000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261214000000_unlock_head_delete_and_replace.sql",
      import.meta.url,
    ),
  );

  assert.equal(indexSource.includes('case "delete_member":'), true);
  assert.equal(indexSource.includes('"staff_delete_member_safely"'), true);
  assert.equal(indexSource.includes("p_replace_existing_head"), true);
  assert.equal(indexSource.includes("ALLOWED_DELETE_MEMBER_TOP_KEYS"), true);
  assert.equal(
    migrationSql.includes("create or replace function public.delete_member_internal("),
    true,
  );
  assert.equal(
    migrationSql.includes("create or replace function public.staff_delete_member_safely("),
    true,
  );
  assert.equal(
    migrationSql.includes("drop function if exists public.autosave_member(uuid, uuid, boolean, bigint, jsonb);"),
    true,
  );
  assert.equal(
    migrationSql.includes("p_replace_existing_head boolean default false"),
    true,
  );
  assert.equal(migrationSql.includes("HEAD_ALREADY_EXISTS"), true);
  assert.equal(migrationSql.includes("set search_path = ''"), true);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(migrationSql), false);
});

Deno.test("wants_competitive_exam_training: legacy member payload accepts true/false/null and rejects non-booleans", () => {
  for (const val of [true, false, null] as const) {
    const okResult = validateAndSanitizeLegacyMemberPayload(
      {
        full_name: "Salman Student",
        gender: "Male",
        relation: "Son",
        wants_competitive_exam_training: val,
      },
      { requireHead: false },
    );
    assert.equal(okResult.ok, true);
    if (okResult.ok) {
      assert.equal(okResult.payload.wants_competitive_exam_training, val);
    }
  }

  for (const invalidVal of ["yes", 1, "true"] as const) {
    const badResult = validateAndSanitizeLegacyMemberPayload(
      {
        full_name: "Salman Student",
        gender: "Male",
        relation: "Son",
        wants_competitive_exam_training: invalidVal,
      },
      { requireHead: false },
    );
    assert.equal(badResult.ok, false);
  }
});

Deno.test("wants_competitive_exam_training: Edge Function index.ts and 20261214120000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const headTransferSource = Deno.readTextFileSync(
    new URL("./head_transfer.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261214120000_add_competitive_exam_training.sql",
      import.meta.url,
    ),
  );

  assert.equal(
    headTransferSource.includes('"wants_competitive_exam_training",'),
    true,
  );
  assert.equal(
    indexSource.includes("interested_in_blood_donation, wants_competitive_exam_training, remarks"),
    true,
  );
  assert.equal(
    indexSource.includes('msgLower.includes("wants_competitive_exam_training")'),
    true,
  );
  assert.equal(
    migrationSql.includes("add column if not exists wants_competitive_exam_training boolean;"),
    true,
  );
  assert.equal(
    migrationSql.includes("wants_competitive_exam_training must be boolean or null"),
    true,
  );
  assert.equal(
    migrationSql.includes("p_replace_existing_head boolean default false"),
    true,
  );
  assert.equal(migrationSql.includes("set search_path = ''"), true);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(migrationSql), false);
});

Deno.test("unmarried_after_30: legacy payload accepts Yes/No/Not Applicable/null, rejects invalid values, and clears on Married", () => {
  for (const val of ["Yes", "No", "Not Applicable", null, "   "] as const) {
    const okResult = validateAndSanitizeLegacyMemberPayload(
      {
        full_name: "Nadia K",
        gender: "Female",
        relation: "Daughter",
        marital_status: "Single",
        unmarried_after_30: val,
      },
      { requireHead: false },
    );
    assert.equal(okResult.ok, true);
    if (okResult.ok) {
      const expected = typeof val === "string" && val.trim().length === 0 ? null : val;
      assert.equal(okResult.payload.unmarried_after_30, expected);
    }
  }

  for (const invalidVal of ["Maybe", "yes", 1] as const) {
    const badResult = validateAndSanitizeLegacyMemberPayload(
      {
        full_name: "Nadia K",
        gender: "Female",
        relation: "Daughter",
        marital_status: "Single",
        unmarried_after_30: invalidVal,
      },
      { requireHead: false },
    );
    assert.equal(badResult.ok, false);
  }

  const marriedClearsResult = validateAndSanitizeLegacyMemberPayload(
    {
      full_name: "Nadia K",
      gender: "Female",
      relation: "Wife",
      marital_status: "Married",
      unmarried_after_30: "Yes",
    },
    { requireHead: false },
  );
  assert.equal(marriedClearsResult.ok, true);
  if (marriedClearsResult.ok) {
    assert.equal(marriedClearsResult.payload.unmarried_after_30, null);
  }
});

Deno.test("unmarried_after_30: Edge Function index.ts and 20261215000000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const headTransferSource = Deno.readTextFileSync(
    new URL("./head_transfer.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261215000000_add_unmarried_after_30.sql",
      import.meta.url,
    ),
  );

  assert.equal(headTransferSource.includes('"unmarried_after_30",'), true);
  assert.equal(indexSource.includes('"unmarried_after_30",'), true);
  assert.equal(indexSource.includes("unmarried_after_30, date_of_birth"), true);
  assert.equal(
    indexSource.includes('msgLower.includes("unmarried_after_30")'),
    true,
  );
  assert.equal(
    migrationSql.includes("add column if not exists unmarried_after_30 text;"),
    true,
  );
  assert.equal(
    migrationSql.includes("members_unmarried_after_30_check"),
    true,
  );
  assert.equal(
    migrationSql.includes("not in ('single', 'divorced', 'widowed')"),
    true,
  );
  assert.equal(
    migrationSql.includes("p_replace_existing_head boolean default false"),
    true,
  );
  assert.equal(migrationSql.includes("set search_path = ''"), true);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(migrationSql), false);
});

Deno.test("password recovery: manage-committee-members staff actions and 20261215120000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261215120000_add_password_recovery_system.sql",
      import.meta.url,
    ),
  );

  assert.equal(indexSource.includes('case "list_password_reset_requests":'), true);
  assert.equal(indexSource.includes('case "issue_password_reset_code":'), true);
  assert.equal(indexSource.includes('case "cancel_password_reset_request":'), true);
  assert.equal(indexSource.includes("generateSixDigitResetCode"), true);

  assert.equal(migrationSql.includes("public.household_security_questions"), true);
  assert.equal(migrationSql.includes("public.password_reset_requests"), true);
  assert.equal(migrationSql.includes("public.password_recovery_rate_limits"), true);
  assert.equal(
    migrationSql.includes("idx_password_reset_requests_one_active_per_house"),
    true,
  );
  assert.equal(
    migrationSql.includes("from public, anon, authenticated;"),
    true,
  );
});

Deno.test("staff password recovery and role-ceiling: manage-committee-members and 20261215180000 contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261215180000_add_staff_password_recovery.sql",
      import.meta.url,
    ),
  );

  // Migration security contracts
  assert.equal(
    migrationSql.includes("public.staff_password_reset_requests"),
    true,
  );
  assert.equal(
    migrationSql.includes("idx_staff_password_reset_requests_one_active_per_user"),
    true,
  );
  assert.equal(
    migrationSql.includes("enable row level security"),
    true,
  );
  assert.equal(
    migrationSql.includes("from public, anon, authenticated;"),
    true,
  );
  assert.equal(
    migrationSql.includes("grant select, insert, update, delete on table public.staff_password_reset_requests"),
    true,
  );
  assert.equal(
    migrationSql.includes("to service_role;"),
    true,
  );

  // manage-committee-members role-ceiling guard on resident issue_password_reset_code
  assert.equal(
    indexSource.includes("issue_password_reset_code staff role check"),
    true,
  );
  assert.equal(
    indexSource.includes("Forbidden: household reset codes cannot be issued for active committee or admin accounts."),
    true,
  );

  // Admin-only staff password recovery actions & remove cancellation
  assert.equal(
    indexSource.includes('case "list_staff_password_reset_requests":'),
    true,
  );
  assert.equal(
    indexSource.includes('case "issue_staff_password_reset_code":'),
    true,
  );
  assert.equal(
    indexSource.includes('case "cancel_staff_password_reset_request":'),
    true,
  );
  assert.equal(
    indexSource.includes("Admin accounts cannot reset passwords via committee recovery codes"),
    true,
  );
  assert.equal(
    indexSource.includes("Password reset codes can only be issued for active committee members"),
    true,
  );
  // Staff removal cancels active staff_password_reset_requests
  const removeIdx = indexSource.indexOf('case "remove":');
  const createIdx = indexSource.indexOf('case "create":', removeIdx);
  const removeBlock = indexSource.slice(removeIdx, createIdx > -1 ? createIdx : undefined);
  assert.equal(removeBlock.includes('"staff_password_reset_requests"'), true);
});

Deno.test("remove has_serious_illness: manage-committee-members and 20261219000000 migration contracts", () => {
  const indexSource = Deno.readTextFileSync(
    new URL("./index.ts", import.meta.url),
  );
  const headTransferSource = Deno.readTextFileSync(
    new URL("./head_transfer.ts", import.meta.url),
  );
  const migrationSql = Deno.readTextFileSync(
    new URL(
      "../../migrations/20261219000000_remove_serious_illness.sql",
      import.meta.url,
    ),
  );

  assert.equal(indexSource.includes("has_serious_illness"), false);
  assert.equal(headTransferSource.includes("has_serious_illness"), false);
  assert.equal(
    migrationSql.includes("drop column if exists has_serious_illness;"),
    true,
  );
  const functionsStartIdx = migrationSql.indexOf(
    "create or replace function public.create_backup_export_snapshot",
  );
  const dropSectionIdx = migrationSql.indexOf("alter table public.members");
  assert.equal(functionsStartIdx > -1 && dropSectionIdx > functionsStartIdx, true);
  const functionsSection = migrationSql.slice(functionsStartIdx, dropSectionIdx);
  assert.equal(functionsSection.includes("has_serious_illness"), false);
  assert.equal(migrationSql.includes("unmarried_after_30"), true);
  assert.equal(migrationSql.includes("has_disability_over_40_percent"), true);
  assert.equal(migrationSql.includes("has_other_health_condition"), true);
  assert.equal(migrationSql.includes("other_health_condition_details"), true);
});
