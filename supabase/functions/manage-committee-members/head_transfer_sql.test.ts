// manage-committee-members/head_transfer_sql.test.ts
// SQL migration structural verification & transactional semantics test suite
// for 20261209020000_household_head_transfer.sql (no live DB side effects).

import assert from "node:assert/strict";

async function readMigrationSql(): Promise<string> {
  const url = new URL(
    "../../migrations/20261209020000_household_head_transfer.sql",
    import.meta.url,
  );
  return await Deno.readTextFile(url);
}

async function readFirstHeadMigrationSql(): Promise<string> {
  const url = new URL(
    "../../migrations/20261209220000_first_head_designation_and_legacy_hea.sql",
    import.meta.url,
  );
  return await Deno.readTextFile(url);
}

async function readHeaHardeningMigrationSql(): Promise<string> {
  const url = new URL(
    "../../migrations/20261210120000_harden_legacy_hea_consistency.sql",
    import.meta.url,
  );
  return await Deno.readTextFile(url);
}

interface SimHouse {
  id: string;
  mahall_house_number: string;
  mahall_ward_number?: string | null;
  locality?: string | null;
  status: string;
  is_approved: boolean;
}

interface SimDetails {
  id: string;
  house_id: string;
  head_name: string | null;
  mahall_ward_number?: string | null;
  locality?: string | null;
  expected_member_count: number | null;
  row_version: number;
}

interface SimMember {
  id: string;
  house_id: string;
  full_name: string | null;
  gender: string | null;
  date_of_birth?: string | null;
  age?: number | null;
  relation: string | null;
  row_version: number;
}

interface SimStaff {
  user_id: string;
  role: "admin" | "committee" | string;
  is_active: boolean;
}

interface SimAuditRow {
  id: string;
  house_id: string;
  previous_head_member_id: string | null;
  new_head_member_id: string;
  previous_head_new_relation: string | null;
  operation_type: "initial_designation" | "legacy_hea_normalization" | "transfer";
  replaced_legacy_relation: string | null;
  actor_user_id: string;
  actor_role: "household" | "committee" | "admin";
  transfer_reason: string | null;
}

class SimDbError extends Error {
  constructor(
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

/**
 * High-fidelity transactional simulator enforcing every invariant verified
 * inside 20261209020000_household_head_transfer.sql:
 * - Atomic transaction snapshot/rollback on any failure
 * - idx_members_one_head_per_house partial unique index
 * - Resident auth.uid() + household_users ownership check
 * - Staff committee_members active + admin/committee role check
 * - Row-version optimistic concurrency across old Head, new Head, and details
 */
class InMemoryHeadTransferDatabase {
  houses = new Map<string, SimHouse>();
  details = new Map<string, SimDetails>();
  members = new Map<string, SimMember>();
  householdUsers = new Map<string, string>(); // user_id -> house_id
  committeeMembers = new Map<string, SimStaff>();
  audits: SimAuditRow[] = [];
  uniqueHeadIndexEnabled = true;

  private enforceUniqueHeadIndex(): void {
    if (!this.uniqueHeadIndexEnabled) return;
    const headsByHouse = new Map<string, number>();
    for (const m of this.members.values()) {
      if (m.relation !== null && m.relation.trim().toLowerCase() === "head") {
        const count = (headsByHouse.get(m.house_id) ?? 0) + 1;
        if (count > 1) {
          throw new SimDbError(
            "23505",
            'duplicate key value violates unique constraint "idx_members_one_head_per_house"',
          );
        }
        headsByHouse.set(m.house_id, count);
      }
    }
  }

  private runTransaction<T>(fn: () => T): T {
    const snapHouses = structuredClone(this.houses);
    const snapDetails = structuredClone(this.details);
    const snapMembers = structuredClone(this.members);
    const snapAudits = structuredClone(this.audits);
    try {
      const result = fn();
      this.enforceUniqueHeadIndex();
      return result;
    } catch (err) {
      this.houses = snapHouses;
      this.details = snapDetails;
      this.members = snapMembers;
      this.audits = snapAudits;
      throw err;
    }
  }

  transferAsResident(
    callerAuthUid: string | null,
    params: {
      houseId: string;
      previousHeadMemberId: string | null;
      newHeadMemberId: string;
      previousHeadNewRelation: string | null;
      expectedPreviousHeadRowVersion: number | null;
      expectedNewHeadRowVersion: number;
      expectedDetailsRowVersion: number | null;
      transferReason?: string | null;
    },
  ) {
    return this.runTransaction(() => {
      if (!callerAuthUid) {
        throw new SimDbError("42501", "Unauthorized");
      }
      const ownedHouseId = this.householdUsers.get(callerAuthUid) ?? null;
      if (!ownedHouseId || ownedHouseId !== params.houseId) {
        throw new SimDbError(
          "42501",
          "Forbidden: caller is not the registered owner of this household.",
        );
      }
      return this.transferInternal(callerAuthUid, "household", params);
    });
  }

  transferAsStaff(
    staffUserId: string | null,
    params: {
      houseId: string;
      previousHeadMemberId: string | null;
      newHeadMemberId: string;
      previousHeadNewRelation: string | null;
      expectedPreviousHeadRowVersion: number | null;
      expectedNewHeadRowVersion: number;
      expectedDetailsRowVersion: number | null;
      transferReason?: string | null;
    },
  ) {
    return this.runTransaction(() => {
      if (!staffUserId) {
        throw new SimDbError("42501", "Unauthorized");
      }
      const staff = this.committeeMembers.get(staffUserId);
      if (
        !staff ||
        !staff.is_active ||
        (staff.role !== "admin" && staff.role !== "committee")
      ) {
        throw new SimDbError(
          "42501",
          "Forbidden: active Admin or Committee account required",
        );
      }
      return this.transferInternal(staffUserId, staff.role, params);
    });
  }

  deleteMemberSafely(
    callerAuthUid: string,
    houseId: string,
    memberId: string,
  ): void {
    this.runTransaction(() => {
      if (this.householdUsers.get(callerAuthUid) !== houseId) {
        throw new SimDbError("42501", "Forbidden");
      }
      const m = this.members.get(memberId);
      if (!m || m.house_id !== houseId) {
        throw new SimDbError("P0002", "Member not found");
      }
      if (m.relation !== null && m.relation.trim().toLowerCase() === "head") {
        throw new SimDbError(
          "P0004",
          "The Household Head record cannot be deleted directly.",
        );
      }
      this.members.delete(memberId);
    });
  }

  autosaveMemberAsResident(
    callerAuthUid: string,
    params: {
      houseId: string;
      memberId: string;
      isUpdate: boolean;
      expectedRowVersion?: number | null;
      payload: {
        full_name?: string | null;
        gender?: string | null;
        relation?: string | null;
      };
    },
  ) {
    return this.runTransaction(() => {
      if (this.householdUsers.get(callerAuthUid) !== params.houseId) {
        throw new SimDbError("42501", "Forbidden");
      }
      const house = this.houses.get(params.houseId);
      if (!house || !["draft", "pending", "approved"].includes(house.status)) {
        throw new SimDbError("P0004", "Invalid status");
      }
      const isDraft = house.status === "draft";
      const otherHeads = [...this.members.values()].filter(
        (m) =>
          m.house_id === params.houseId &&
          m.id !== params.memberId &&
          (m.relation ?? "").trim().toLowerCase() === "head",
      );
      const otherHeas = [...this.members.values()].filter(
        (m) =>
          m.house_id === params.houseId &&
          m.id !== params.memberId &&
          (m.relation ?? "").trim().toLowerCase() === "hea",
      );
      const cleanRel = params.payload.relation?.trim() ?? null;
      const isHeaRel = cleanRel !== null && cleanRel.toLowerCase() === "hea";
      const willBeHead = cleanRel !== null && cleanRel.toLowerCase() === "head";
      const normalizedRel = willBeHead ? "Head" : cleanRel;
      const houseDetails = [...this.details.values()].find(
        (d) => d.house_id === params.houseId,
      ) ?? null;

      if (params.isUpdate) {
        const existing = this.members.get(params.memberId);
        if (!existing || existing.house_id !== params.houseId) {
          throw new SimDbError("40001", "Not found");
        }
        if (existing.row_version !== params.expectedRowVersion) {
          throw new SimDbError("40001", "Stale version");
        }
        const existingNorm = (existing.relation ?? "").trim().toLowerCase();
        if (params.payload.relation !== undefined && isHeaRel && existingNorm !== "hea") {
          throw new SimDbError(
            "22023",
            'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.',
          );
        }
        const wasHead = existingNorm === "head";
        const effectiveRel =
          params.payload.relation !== undefined ? normalizedRel : existing.relation;
        const effectiveWillBeHead =
          (effectiveRel ?? "").trim().toLowerCase() === "head";

        if (!wasHead && effectiveWillBeHead) {
          if (otherHeads.length > 0) {
            throw new SimDbError("23505", "A Household Head record already exists for this household.");
          }
          if (otherHeas.length > 0) {
            throw new SimDbError("P0004", 'Legacy incomplete Head ("hea") record exists for this household.');
          }
        }
        if (params.payload.relation !== undefined) existing.relation = normalizedRel;
        if (params.payload.full_name !== undefined) existing.full_name = params.payload.full_name;
        if (params.payload.gender !== undefined) existing.gender = params.payload.gender;
        existing.row_version += 1;

        if (wasHead && !effectiveWillBeHead && houseDetails) {
          houseDetails.head_name = null;
        } else if (effectiveWillBeHead && houseDetails && existing.full_name) {
          houseDetails.head_name = existing.full_name;
        }

        this.enforceUniqueHeadIndex();
        return { ...existing };
      }

      if (isHeaRel) {
        throw new SimDbError(
          "22023",
          'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.',
        );
      }

      if (willBeHead) {
        if (otherHeads.length > 0) {
          throw new SimDbError("23505", "A Household Head record already exists");
        }
        if (otherHeas.length > 0) {
          throw new SimDbError("P0004", 'Legacy incomplete Head ("hea") record exists');
        }
      }
      const created: SimMember = {
        id: params.memberId,
        house_id: params.houseId,
        full_name: params.payload.full_name ?? null,
        gender: params.payload.gender ?? null,
        relation: normalizedRel,
        row_version: 1,
      };
      this.members.set(created.id, created);
      this.enforceUniqueHeadIndex();
      return { ...created };
    });
  }

  staffUpdateMemberSafely(
    staffUserId: string | null,
    params: {
      houseId: string;
      memberId: string;
      expectedRowVersion: number;
      updates: {
        full_name?: string | null;
        gender?: string | null;
        relation?: string | null;
      };
    },
  ) {
    return this.runTransaction(() => {
      if (!staffUserId) {
        throw new SimDbError("42501", "Unauthorized");
      }
      const staff = this.committeeMembers.get(staffUserId);
      if (
        !staff ||
        !staff.is_active ||
        (staff.role !== "admin" && staff.role !== "committee")
      ) {
        throw new SimDbError(
          "42501",
          "Forbidden: active Admin or Committee account required",
        );
      }
      const house = this.houses.get(params.houseId);
      if (!house) {
        throw new SimDbError("P0002", "Household not found");
      }
      if (!["draft", "pending", "approved"].includes(house.status)) {
        throw new SimDbError("P0004", "Invalid status");
      }
      const existing = this.members.get(params.memberId);
      if (!existing || existing.house_id !== params.houseId) {
        throw new SimDbError("40001", "Not found");
      }
      if (existing.row_version !== params.expectedRowVersion) {
        throw new SimDbError("40001", "Stale version");
      }

      const otherHeads = [...this.members.values()].filter(
        (m) =>
          m.house_id === params.houseId &&
          m.id !== params.memberId &&
          (m.relation ?? "").trim().toLowerCase() === "head",
      );
      const otherHeas = [...this.members.values()].filter(
        (m) =>
          m.house_id === params.houseId &&
          m.id !== params.memberId &&
          (m.relation ?? "").trim().toLowerCase() === "hea",
      );
      const existingNorm = (existing.relation ?? "").trim().toLowerCase();
      const wasHead = existingNorm === "head";
      const cleanRel =
        params.updates.relation !== undefined
          ? (params.updates.relation?.trim() ?? null)
          : existing.relation;
      const isHeaRel = cleanRel !== null && cleanRel.toLowerCase() === "hea";
      if (params.updates.relation !== undefined && isHeaRel && existingNorm !== "hea") {
        throw new SimDbError(
          "22023",
          'Relationship cannot be incomplete value "hea". Enter a full family relationship or Household Head.',
        );
      }
      const willBeHead = cleanRel !== null && cleanRel.toLowerCase() === "head";
      const normalizedRel = willBeHead ? "Head" : cleanRel;

      if (!wasHead && willBeHead) {
        if (otherHeads.length > 0) {
          throw new SimDbError("23505", "A Household Head record already exists for this household.");
        }
        if (otherHeas.length > 0) {
          throw new SimDbError("P0004", 'Legacy incomplete Head ("hea") record exists for this household.');
        }
      }

      if (params.updates.relation !== undefined) existing.relation = normalizedRel;
      if (params.updates.full_name !== undefined) existing.full_name = params.updates.full_name;
      if (params.updates.gender !== undefined) existing.gender = params.updates.gender;
      existing.row_version += 1;

      const houseDetails = [...this.details.values()].find(
        (d) => d.house_id === params.houseId,
      ) ?? null;
      if (wasHead && !willBeHead && houseDetails) {
        houseDetails.head_name = null;
      } else if (willBeHead && houseDetails && existing.full_name) {
        houseDetails.head_name = existing.full_name;
      }

      this.enforceUniqueHeadIndex();
      return { ...existing };
    });
  }

  private transferInternal(
    actorUserId: string,
    actorRole: "household" | "committee" | "admin",
    params: {
      houseId: string;
      previousHeadMemberId: string | null;
      newHeadMemberId: string;
      previousHeadNewRelation: string | null;
      expectedPreviousHeadRowVersion: number | null;
      expectedNewHeadRowVersion: number;
      expectedDetailsRowVersion: number | null;
      transferReason?: string | null;
    },
  ) {
    const house = this.houses.get(params.houseId);
    if (!house) {
      throw new SimDbError("P0002", `Household not found: ${params.houseId}`);
    }
    if (!["draft", "pending", "approved"].includes(house.status)) {
      throw new SimDbError(
        "P0004",
        `Household Head transfer is not allowed in current household status (${house.status}).`,
      );
    }
    if (
      (house.status === "approved" && !house.is_approved) ||
      (["draft", "pending"].includes(house.status) && house.is_approved)
    ) {
      throw new SimDbError(
        "P0004",
        `Household status and approval state are inconsistent (${house.status} / ${house.is_approved}). Reconcile household status before transferring Household Head.`,
      );
    }

    const prevRel = (params.previousHeadNewRelation ?? "").trim();
    const hasPrevId = params.previousHeadMemberId !== null;
    const hasPrevRel = prevRel.length > 0;
    const hasPrevVer = params.expectedPreviousHeadRowVersion !== null;

    if (hasPrevId || hasPrevRel || hasPrevVer) {
      if (!(hasPrevId && hasPrevRel && hasPrevVer)) {
        throw new SimDbError(
          "22023",
          "Previous Household Head ID, new relationship, and row version must all be provided together or omitted together.",
        );
      }
      if (params.previousHeadMemberId === params.newHeadMemberId) {
        throw new SimDbError(
          "22023",
          "The new Household Head must be a different member from the current Household Head.",
        );
      }
      if (prevRel.length > 80) {
        throw new SimDbError(
          "22023",
          "Previous Household Head relationship must not exceed 80 characters.",
        );
      }
      if (prevRel.toLowerCase() === "head") {
        throw new SimDbError(
          "22023",
          "Previous Household Head relationship cannot be Head.",
        );
      }
      if (prevRel.toLowerCase() === "hea") {
        throw new SimDbError(
          "22023",
          'Previous Household Head relationship cannot be incomplete value "hea". Enter a full family relationship.',
        );
      }
    }

    const heads = [...this.members.values()].filter(
      (m) =>
        m.house_id === params.houseId &&
        m.relation !== null &&
        m.relation.trim().toLowerCase() === "head",
    );
    const heas = [...this.members.values()].filter(
      (m) =>
        m.house_id === params.houseId &&
        m.relation !== null &&
        m.relation.trim().toLowerCase() === "hea",
    );

    if (heads.length > 1) {
      throw new SimDbError(
        "23505",
        "Multiple Household Head records exist for this household.",
      );
    }

    let oldHead: SimMember | null = null;
    let operationType: "initial_designation" | "legacy_hea_normalization" | "transfer";
    let replacedLegacyRelation: string | null = null;

    if (heads.length === 1) {
      if (heas.length > 0) {
        throw new SimDbError(
          "P0004",
          'This household has both a Household Head and unresolved incomplete legacy "hea" relationship(s). Update or remove the "hea" member record before transferring Household Head.',
        );
      }
      if (!hasPrevId) {
        throw new SimDbError(
          "23505",
          "A Household Head record already exists for this household; specify the current Head new relationship to transfer Household Head.",
        );
      }
      oldHead = heads[0];
      if (
        oldHead.id !== params.previousHeadMemberId ||
        oldHead.row_version !== params.expectedPreviousHeadRowVersion
      ) {
        throw new SimDbError(
          "40001",
          "Current Household Head record changed elsewhere; reload before transferring.",
        );
      }
      operationType = "transfer";
    } else if (heas.length > 1) {
      throw new SimDbError(
        "P0004",
        'Multiple members have ambiguous incomplete legacy "hea" relationships in this household. Update those members before setting the Household Head.',
      );
    } else if (heas.length === 1) {
      const heaMember = heas[0];
      replacedLegacyRelation = heaMember.relation;
      operationType = "legacy_hea_normalization";
      if (heaMember.id === params.newHeadMemberId) {
        if (hasPrevId) {
          throw new SimDbError(
            "40001",
            "Current Household Head changed elsewhere; reload before continuing.",
          );
        }
        oldHead = null;
      } else {
        if (!hasPrevId) {
          throw new SimDbError(
            "P0004",
            'Legacy incomplete Head ("hea") record exists for this household. Specify their new family relationship or set that member as Household Head.',
          );
        }
        if (
          heaMember.id !== params.previousHeadMemberId ||
          heaMember.row_version !== params.expectedPreviousHeadRowVersion
        ) {
          throw new SimDbError(
            "40001",
            "Current Household Head record changed elsewhere; reload before transferring.",
          );
        }
        oldHead = heaMember;
      }
    } else {
      if (hasPrevId) {
        throw new SimDbError(
          "40001",
          "No current Household Head record exists for this household.",
        );
      }
      operationType = "initial_designation";
    }

    const newHead = this.members.get(params.newHeadMemberId);
    if (!newHead || newHead.house_id !== params.houseId) {
      throw new SimDbError(
        "P0002",
        "Selected successor member was not found in this household.",
      );
    }
    if (
      (oldHead && newHead.id === oldHead.id) ||
      (newHead.relation ?? "").trim().toLowerCase() === "head"
    ) {
      throw new SimDbError(
        "22023",
        "The selected member is already the current Household Head.",
      );
    }
    if (newHead.row_version !== params.expectedNewHeadRowVersion) {
      throw new SimDbError(
        "40001",
        "Selected successor member changed elsewhere; reload before transferring.",
      );
    }
    const newHeadName = (newHead.full_name ?? "").trim();
    if (!newHeadName) {
      throw new SimDbError(
        "P0004",
        "Selected successor member must have a non-empty full name before becoming Household Head.",
      );
    }
    if (!newHead.gender || !["Male", "Female", "Other"].includes(newHead.gender)) {
      throw new SimDbError(
        "P0004",
        "Selected successor member must have a valid gender (Male, Female, or Other) before becoming Household Head.",
      );
    }

    const validateLegacyAgeOrDob = (m: SimMember, label: string) => {
      const todayIso = "2026-12-09";
      if (m.date_of_birth) {
        if (m.date_of_birth > todayIso) {
          throw new SimDbError(
            "P0004",
            `${label} has a future date of birth. Update the member record before transferring Household Head.`,
          );
        }
        const birthYear = Number(m.date_of_birth.slice(0, 4));
        const ageYears = 2026 - birthYear;
        if (ageYears < 0 || ageYears > 130) {
          throw new SimDbError(
            "P0004",
            `${label} has an out-of-range date of birth (age 0 to 130). Update the member record before transferring Household Head.`,
          );
        }
      } else if (m.age !== undefined && m.age !== null && (m.age < 0 || m.age > 130)) {
        throw new SimDbError(
          "P0004",
          `${label} has an invalid age (must be 0 to 130). Update the member record before transferring Household Head.`,
        );
      }
    };
    if (oldHead) {
      validateLegacyAgeOrDob(oldHead, "Current Household Head");
    }
    validateLegacyAgeOrDob(newHead, "Selected successor member");

    let hd = [...this.details.values()].find((d) => d.house_id === params.houseId);
    if (hd) {
      if (
        params.expectedDetailsRowVersion === null ||
        hd.row_version !== params.expectedDetailsRowVersion
      ) {
        throw new SimDbError(
          "40001",
          "Household details changed elsewhere; reload before transferring.",
        );
      }
      const officialWard = (house.mahall_ward_number ?? "").trim();
      const officialLocality = (house.locality ?? "").trim();
      const detailsWard = (hd.mahall_ward_number ?? "").trim();
      const detailsLocality = (hd.locality ?? "").trim();
      if (officialWard && detailsWard && officialWard !== detailsWard) {
        throw new SimDbError(
          "P0004",
          "Stored household ward conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.",
        );
      }
      if (officialLocality && detailsLocality && officialLocality !== detailsLocality) {
        throw new SimDbError(
          "P0004",
          "Stored household locality conflicts with the official house assignment. Reconcile with the official house values before transferring Household Head.",
        );
      }
    } else if (house.status !== "draft") {
      throw new SimDbError("P0002", "Household details record was not found");
    }

    // Demote old Head (or replaced 'hea') first when present
    if (oldHead) {
      oldHead.relation = prevRel;
      oldHead.row_version += 1;
      this.enforceUniqueHeadIndex();
    }

    // Promote new Head next (never overwriting personal full_name)
    newHead.relation = "Head";
    newHead.row_version += 1;
    this.enforceUniqueHeadIndex();

    // Sync house_details.head_name without altering expected_member_count
    if (!hd) {
      hd = {
        id: `d-${this.details.size + 1}`,
        house_id: params.houseId,
        head_name: newHeadName,
        mahall_ward_number: house.mahall_ward_number ?? null,
        locality: house.locality ?? null,
        expected_member_count: null,
        row_version: 1,
      };
      this.details.set(hd.id, hd);
    } else if (hd.head_name !== newHeadName) {
      hd.head_name = newHeadName;
      hd.row_version += 1;
    }

    const cleanReason =
      params.transferReason && params.transferReason.trim().length > 0
        ? params.transferReason.trim()
        : null;
    if (cleanReason && cleanReason.length > 300) {
      throw new SimDbError("22023", "Transfer reason must not exceed 300 characters.");
    }

    const audit: SimAuditRow = {
      id: `audit-${this.audits.length + 1}`,
      house_id: params.houseId,
      previous_head_member_id: oldHead ? oldHead.id : null,
      new_head_member_id: newHead.id,
      previous_head_new_relation: oldHead ? prevRel : null,
      operation_type: operationType,
      replaced_legacy_relation: replacedLegacyRelation,
      actor_user_id: actorUserId,
      actor_role: actorRole,
      transfer_reason: cleanReason,
    };
    this.audits.push(audit);

    return {
      operation_type: operationType,
      previous_head: oldHead ? { ...oldHead } : null,
      new_head: { ...newHead },
      details: hd ? { ...hd } : null,
      household: { ...house },
      audit,
    };
  }
}

Deno.test("Migration SQL defines secure ownership, locks, grants, audit RLS, and untouched invariants", async () => {
  const sql = await readMigrationSql();

  // Required functions & table
  assert.equal(sql.includes("create table public.household_head_transfer_audit"), true);
  assert.equal(sql.includes("create or replace function public.transfer_household_head_internal"), true);
  assert.equal(sql.includes("create or replace function public.transfer_household_head"), true);
  assert.equal(sql.includes("create or replace function public.staff_transfer_household_head"), true);

  // Strict security definer & empty search_path on all functions
  assert.equal(sql.match(/security definer\s+set search_path = ''/g)?.length, 3);

  // Strict lock hierarchy: committee_members FOR SHARE -> acquire_household_mutation_locks
  assert.equal(sql.includes("for share;"), true);
  assert.equal(sql.includes("public.acquire_household_mutation_locks(p_house_id)"), true);

  // Resident auth.uid() & household_users check
  assert.equal(sql.includes("auth.uid()"), true);
  assert.equal(sql.includes("from public.household_users"), true);
  assert.equal(sql.includes("public.get_authenticated_household_id()"), true);

  // Least-privilege grants
  assert.equal(
    sql.includes("grant execute on function public.transfer_household_head(\n  uuid, uuid, uuid, text, bigint, bigint, bigint, text\n) to authenticated;"),
    true,
  );
  assert.equal(
    sql.includes("grant execute on function public.staff_transfer_household_head(\n  uuid, uuid, uuid, uuid, text, bigint, bigint, bigint, text\n) to service_role;"),
    true,
  );
  assert.equal(
    sql.includes("revoke all on table public.household_head_transfer_audit\n  from public, anon, authenticated, service_role;"),
    true,
  );

  // Audit table avoids personal-name snapshots and FK traps blocking member deletion
  const auditDdlMatch = /create table public\.household_head_transfer_audit\s*\(([\s\S]*?)\);/.exec(sql);
  assert.ok(auditDdlMatch);
  const auditDdl = auditDdlMatch[1];
  assert.equal(auditDdl.includes("previous_head_name"), false);
  assert.equal(auditDdl.includes("new_head_name"), false);
  assert.equal(auditDdl.includes("full_name"), false);

  // Preserves unique index & existing functions without pg_catalog keyword traps
  assert.equal(sql.includes("idx_members_one_head_per_house"), true);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(sql), false);

  // Verify ward/locality, DOB/age, and status/is_approved guards exist in SQL
  assert.equal(sql.includes("Stored household ward conflicts with the official house assignment"), true);
  assert.equal(sql.includes("Stored household locality conflicts with the official house assignment"), true);
  assert.equal(sql.includes("Household status and approval state are inconsistent"), true);
  assert.equal(sql.includes("future date of birth"), true);
  assert.equal(sql.includes("invalid age (must be 0 to 130)"), true);

  // Never calls DELETE on public.members
  assert.equal(/delete\s+from\s+public\.members/i.test(sql), false);
});

Deno.test("Resident authorization rejects other houses and unauthenticated calls", () => {
  const db = new InMemoryHeadTransferDatabase();
  db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
  db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: 2, row_version: 1 });
  db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
  db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
  db.householdUsers.set("u1", "h1");
  db.householdUsers.set("u2", "h2");

  // Unauthenticated
  assert.throws(
    () =>
      db.transferAsResident(null, {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m2",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "42501",
  );

  // Different household owner trying to transfer h1's Head
  assert.throws(
    () =>
      db.transferAsResident("u2", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m2",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "42501",
  );

  // Household user cannot call staff RPC
  assert.throws(
    () =>
      db.transferAsStaff("u1", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m2",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "42501",
  );
});

Deno.test("Draft, pending, and approved transfers preserve old Head, names, counts, unique Head invariant, and create audit rows", () => {
  for (const status of ["draft", "pending", "approved"] as const) {
    const db = new InMemoryHeadTransferDatabase();
    const approvedFlag = status === "approved";
    const expectedCount = status === "approved" ? null : 3; // Verify NULL and numeric preservation
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status, is_approved: approvedFlag });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: expectedCount, row_version: 2 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 3 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Fathima", gender: "Female", relation: "Wife", row_version: 4 });
    db.members.set("m3", { id: "m3", house_id: "h1", full_name: "Bilal", gender: "Male", relation: "Son", row_version: 5 });
    db.householdUsers.set("u-owner", "h1");
    db.committeeMembers.set("u-admin", { user_id: "u-admin", role: "admin", is_active: true });
    db.committeeMembers.set("u-committee", { user_id: "u-committee", role: "committee", is_active: true });

    const res =
      status === "draft"
        ? db.transferAsResident("u-owner", {
            houseId: "h1",
            previousHeadMemberId: "m1",
            newHeadMemberId: "m2",
            previousHeadNewRelation: "Spouse",
            expectedPreviousHeadRowVersion: 3,
            expectedNewHeadRowVersion: 4,
            expectedDetailsRowVersion: 2,
            transferReason: "Unable to manage household",
          })
        : db.transferAsStaff(status === "pending" ? "u-committee" : "u-admin", {
            houseId: "h1",
            previousHeadMemberId: "m1",
            newHeadMemberId: "m2",
            previousHeadNewRelation: "Spouse",
            expectedPreviousHeadRowVersion: 3,
            expectedNewHeadRowVersion: 4,
            expectedDetailsRowVersion: 2,
            transferReason: "Committee verified transfer",
          });

    // Previous Head stays preserved with unchanged full_name and ordinary relation
    const oldHead = db.members.get("m1")!;
    assert.equal(oldHead.full_name, "Sulaiman");
    assert.equal(oldHead.relation, "Spouse");
    assert.equal(oldHead.row_version, 4);

    // New Head promoted cleanly
    const newHead = db.members.get("m2")!;
    assert.equal(newHead.full_name, "Fathima");
    assert.equal(newHead.relation, "Head");
    assert.equal(newHead.row_version, 5);

    // Other member untouched & total members unchanged
    assert.equal(db.members.size, 3);
    assert.equal(db.members.get("m3")!.relation, "Son");

    // Expected member count (including NULL) & approval flags preserved
    assert.equal(res.details?.head_name, "Fathima");
    assert.equal(res.details?.expected_member_count, expectedCount);
    assert.equal(db.houses.get("h1")!.status, status);
    assert.equal(db.houses.get("h1")!.is_approved, approvedFlag);

    // Exact 1 Head in household
    const headCount = [...db.members.values()].filter(
      (m) => m.house_id === "h1" && m.relation?.toLowerCase() === "head",
    ).length;
    assert.equal(headCount, 1);

    // Audit record captured cleanly without personal name fields
    assert.equal(db.audits.length, 1);
    assert.equal(db.audits[0].previous_head_member_id, "m1");
    assert.equal(db.audits[0].new_head_member_id, "m2");
    assert.equal(db.audits[0].previous_head_new_relation, "Spouse");

    // Old Head can later be permanently deleted via separate workflow, while new Head cannot
    assert.throws(
      () => db.deleteMemberSafely("u-owner", "h1", "m2"),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004",
    );
    db.deleteMemberSafely("u-owner", "h1", "m1");
    assert.equal(db.members.has("m1"), false);
  }
});

Deno.test("Concurrent transfer, stale row_version, invalid successor/relation roll back completely", () => {
  const db = new InMemoryHeadTransferDatabase();
  db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
  db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: 3, row_version: 1 });
  db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
  db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
  db.members.set("m3", { id: "m3", house_id: "h1", full_name: "Amina", gender: "Female", relation: "Daughter", row_version: 1 });
  db.members.set("m4", { id: "m4", house_id: "h1", full_name: "Baby", gender: null, relation: "Daughter", row_version: 1 });
  db.householdUsers.set("u1", "h1");
  db.committeeMembers.set("u-admin", { user_id: "u-admin", role: "admin", is_active: true });

  // Invalid successor (missing gender) -> full rollback
  assert.throws(
    () =>
      db.transferAsResident("u1", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m4",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "P0004",
  );
  assert.equal(db.members.get("m1")!.relation, "Head");
  assert.equal(db.audits.length, 0);

  // Previous Head relation = 'Head' -> rejected & rolled back
  assert.throws(
    () =>
      db.transferAsResident("u1", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m2",
        previousHeadNewRelation: "head",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "22023",
  );
  assert.equal(db.members.get("m1")!.relation, "Head");
  assert.equal(db.audits.length, 0);

  // Simulate two racers reading version 1: first transfer succeeds...
  db.transferAsResident("u1", {
    houseId: "h1",
    previousHeadMemberId: "m1",
    newHeadMemberId: "m2",
    previousHeadNewRelation: "Father",
    expectedPreviousHeadRowVersion: 1,
    expectedNewHeadRowVersion: 1,
    expectedDetailsRowVersion: 1,
  });

  // ...second concurrent transfer using stale Head/version fails with 40001 cleanly
  assert.throws(
    () =>
      db.transferAsStaff("u-admin", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m3",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "40001",
  );

  assert.equal(db.members.get("m2")!.relation, "Head");
  assert.equal(db.members.get("m1")!.relation, "Father");
  assert.equal(db.members.get("m3")!.relation, "Daughter");
  assert.equal(db.audits.length, 1);
});

Deno.test("Ward mismatch, locality mismatch, invalid legacy age/DOB, inconsistent status abort cleanly; draft transfer without details inserts minimal house_details", () => {
  // 1. Ward mismatch rejection & rollback
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", {
      id: "h1",
      mahall_house_number: "101",
      mahall_ward_number: "1",
      locality: "Ward 1 West",
      status: "approved",
      is_approved: true,
    });
    db.details.set("d1", {
      id: "d1",
      house_id: "h1",
      head_name: "Sulaiman",
      mahall_ward_number: "2",
      locality: "Ward 1 West",
      expected_member_count: 2,
      row_version: 1,
    });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
    db.householdUsers.set("u1", "h1");

    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: "m1",
          newHeadMemberId: "m2",
          previousHeadNewRelation: "Father",
          expectedPreviousHeadRowVersion: 1,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("ward conflicts"),
    );
    assert.equal(db.members.get("m1")!.relation, "Head");
    assert.equal(db.details.get("d1")!.mahall_ward_number, "2");
    assert.equal(db.audits.length, 0);
  }

  // 2. Locality mismatch rejection & rollback
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", {
      id: "h1",
      mahall_house_number: "101",
      mahall_ward_number: "1",
      locality: "Official Locality",
      status: "pending",
      is_approved: false,
    });
    db.details.set("d1", {
      id: "d1",
      house_id: "h1",
      head_name: "Sulaiman",
      mahall_ward_number: "1",
      locality: "Stale Details Locality",
      expected_member_count: 2,
      row_version: 1,
    });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
    db.committeeMembers.set("u-committee", { user_id: "u-committee", role: "committee", is_active: true });

    assert.throws(
      () =>
        db.transferAsStaff("u-committee", {
          houseId: "h1",
          previousHeadMemberId: "m1",
          newHeadMemberId: "m2",
          previousHeadNewRelation: "Father",
          expectedPreviousHeadRowVersion: 1,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("locality conflicts"),
    );
    assert.equal(db.details.get("d1")!.locality, "Stale Details Locality");
    assert.equal(db.audits.length, 0);
  }

  // 3. Invalid legacy DOB (future) & invalid legacy age (> 130) rejection + rollback
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: null, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", date_of_birth: "2099-01-01", relation: "Head", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", age: 150, relation: "Son", row_version: 1 });
    db.householdUsers.set("u1", "h1");

    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: "m1",
          newHeadMemberId: "m2",
          previousHeadNewRelation: "Father",
          expectedPreviousHeadRowVersion: 1,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("date of birth"),
    );
    db.members.get("m1")!.date_of_birth = null;
    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: "m1",
          newHeadMemberId: "m2",
          previousHeadNewRelation: "Father",
          expectedPreviousHeadRowVersion: 1,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("invalid age"),
    );
    assert.equal(db.audits.length, 0);
  }

  // 4. Inconsistent (status, is_approved) rejected cleanly
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: false });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: 2, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
    db.committeeMembers.set("u-admin", { user_id: "u-admin", role: "admin", is_active: true });

    assert.throws(
      () =>
        db.transferAsStaff("u-admin", {
          houseId: "h1",
          previousHeadMemberId: "m1",
          newHeadMemberId: "m2",
          previousHeadNewRelation: "Father",
          expectedPreviousHeadRowVersion: 1,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("inconsistent"),
    );
    assert.equal(db.audits.length, 0);
  }

  // 5. Draft transfer without existing house_details inserts minimal house_details preserving NULL count
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", mahall_ward_number: "1", locality: "East", status: "draft", is_approved: false });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 1 });
    db.committeeMembers.set("u-committee", { user_id: "u-committee", role: "committee", is_active: true });

    const res = db.transferAsStaff("u-committee", {
      houseId: "h1",
      previousHeadMemberId: "m1",
      newHeadMemberId: "m2",
      previousHeadNewRelation: "Father",
      expectedPreviousHeadRowVersion: 1,
      expectedNewHeadRowVersion: 1,
      expectedDetailsRowVersion: null,
    });
    assert.equal(res.details?.head_name, "Imran");
    assert.equal(res.details?.expected_member_count, null);
    assert.equal(res.details?.row_version, 1);
    assert.equal(db.members.get("m2")!.relation, "Head");
    assert.equal(db.members.get("m1")!.relation, "Father");
  }
});

Deno.test("20261209220000 migration SQL supports initial Head designation and legacy hea safely while preserving UPDATE protections", async () => {
  const sql = await readFirstHeadMigrationSql();

  assert.equal(sql.includes("alter table public.household_head_transfer_audit"), true);
  assert.equal(sql.includes("alter column previous_head_member_id drop not null"), true);
  assert.equal(sql.includes("alter column previous_head_new_relation drop not null"), true);
  assert.equal(sql.includes("'initial_designation'"), true);
  assert.equal(sql.includes("'legacy_hea_normalization'"), true);
  assert.equal(sql.includes("'legacy_hea_member_count'"), true);
  assert.equal(sql.includes("'legacy_hea_member_id'"), true);
  assert.equal(sql.match(/security definer\s+set search_path = ''/g)?.length, 5);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(sql), false);

  // Ordinary UPDATE via autosave_member still blocks converting non-Head / post-submit member to Head
  assert.equal(sql.includes("if not v_was_head and v_will_be_head then"), true);
  assert.equal(sql.includes("Use Set as Household Head."), true);

  // Inserting new Head across draft/pending/approved is allowed ONLY when zero Head and zero 'hea' exist
  assert.equal(sql.includes("A Household Head record already exists for this household."), true);
  assert.equal(sql.includes('Legacy incomplete Head ("hea") record exists for this household.'), true);
  assert.equal(/if\s+v_house_status\s*=\s*'approved'\s+then[\s\S]*Adding a Household Head to an approved household/i.test(sql), false);
});

Deno.test("Headless first-Head designation, subsequent transfer, legacy hea normalization, and ambiguity protection", () => {
  // 1. Headless households (draft, pending, approved): direct first Head designation without prior relation + preserves count
  for (const status of ["draft", "pending", "approved"] as const) {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status, is_approved: status === "approved" });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Placeholder", expected_member_count: status === "approved" ? null : 2, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Salim", gender: "Male", relation: "Son", row_version: 2 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Amina", gender: "Female", relation: "Daughter", row_version: 1 });
    db.householdUsers.set("u1", "h1");

    const firstRes = db.transferAsResident("u1", {
      houseId: "h1",
      previousHeadMemberId: null,
      newHeadMemberId: "m1",
      previousHeadNewRelation: null,
      expectedPreviousHeadRowVersion: null,
      expectedNewHeadRowVersion: 2,
      expectedDetailsRowVersion: 1,
    });
    assert.equal(firstRes.operation_type, "initial_designation");
    assert.equal(firstRes.previous_head, null);
    assert.equal(db.members.get("m1")!.relation, "Head");
    assert.equal(db.details.get("d1")!.head_name, "Salim");
    assert.equal(db.details.get("d1")!.expected_member_count, status === "approved" ? null : 2);
    assert.equal(db.audits[0].operation_type, "initial_designation");
    assert.equal(db.audits[0].previous_head_member_id, null);

    // Concurrent second "first Head" call without previousHeadMemberId fails cleanly (23505)
    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: null,
          newHeadMemberId: "m2",
          previousHeadNewRelation: null,
          expectedPreviousHeadRowVersion: null,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 2,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "23505",
    );

    // Subsequent normal Head transfer demotes Salim -> Brother and promotes Amina -> Head cleanly
    const transferRes = db.transferAsResident("u1", {
      houseId: "h1",
      previousHeadMemberId: "m1",
      newHeadMemberId: "m2",
      previousHeadNewRelation: "Brother",
      expectedPreviousHeadRowVersion: 3,
      expectedNewHeadRowVersion: 1,
      expectedDetailsRowVersion: 2,
    });
    assert.equal(transferRes.operation_type, "transfer");
    assert.equal(db.members.get("m1")!.relation, "Brother");
    assert.equal(db.members.get("m2")!.relation, "Head");
    assert.equal(db.members.get("m1")!.full_name, "Salim");
  }

  // 2. Single legacy 'hea' record:
  //    a) Normalizing that member directly needs no prior relation
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Hamsa", expected_member_count: 2, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Hamsa", gender: "Male", relation: "hea", row_version: 4 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 2 });
    db.householdUsers.set("u1", "h1");

    // Promoting Imran WITHOUT resolving Hamsa ('hea') is blocked cleanly
    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: null,
          newHeadMemberId: "m2",
          previousHeadNewRelation: null,
          expectedPreviousHeadRowVersion: null,
          expectedNewHeadRowVersion: 2,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes('("hea")'),
    );

    // Direct normalization of m1 ('hea' -> 'Head') succeeds cleanly
    const res = db.transferAsResident("u1", {
      houseId: "h1",
      previousHeadMemberId: null,
      newHeadMemberId: "m1",
      previousHeadNewRelation: null,
      expectedPreviousHeadRowVersion: null,
      expectedNewHeadRowVersion: 4,
      expectedDetailsRowVersion: 1,
    });
    assert.equal(res.operation_type, "legacy_hea_normalization");
    assert.equal(db.members.get("m1")!.relation, "Head");
    assert.equal(db.audits[0].replaced_legacy_relation, "hea");
  }

  //    b) Promoting sibling Imran while single legacy 'hea' (Hamsa) explicitly gets new relation 'Father'
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "pending", is_approved: false });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Hamsa", expected_member_count: 2, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Hamsa", gender: "Male", relation: "Hea", row_version: 4 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Imran", gender: "Male", relation: "Son", row_version: 2 });
    db.committeeMembers.set("staff-1", { user_id: "staff-1", role: "committee", is_active: true });

    const res = db.transferAsStaff("staff-1", {
      houseId: "h1",
      previousHeadMemberId: "m1",
      newHeadMemberId: "m2",
      previousHeadNewRelation: "Father",
      expectedPreviousHeadRowVersion: 4,
      expectedNewHeadRowVersion: 2,
      expectedDetailsRowVersion: 1,
    });
    assert.equal(res.operation_type, "legacy_hea_normalization");
    assert.equal(db.members.get("m1")!.relation, "Father");
    assert.equal(db.members.get("m2")!.relation, "Head");
    assert.equal(db.details.get("d1")!.head_name, "Imran");
    assert.equal(db.audits[0].replaced_legacy_relation, "Hea");
  }

  // 3. Multiple ambiguous 'hea' rows -> blocks silent overwrite & blocks new Head insert until resolved
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Hamsa", expected_member_count: 2, row_version: 1 });
    db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Hamsa", gender: "Male", relation: "hea", row_version: 1 });
    db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Fathima", gender: "Female", relation: "hea", row_version: 1 });
    db.householdUsers.set("u1", "h1");

    assert.throws(
      () =>
        db.transferAsResident("u1", {
          houseId: "h1",
          previousHeadMemberId: null,
          newHeadMemberId: "m1",
          previousHeadNewRelation: null,
          expectedPreviousHeadRowVersion: null,
          expectedNewHeadRowVersion: 1,
          expectedDetailsRowVersion: 1,
        }),
      (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes("ambiguous"),
    );

    // Fix m2 to Wife via normal Edit Member -> now m1 ('hea') normalizes cleanly to Head
    db.autosaveMemberAsResident("u1", {
      houseId: "h1",
      memberId: "m2",
      isUpdate: true,
      expectedRowVersion: 1,
      payload: { relation: "Wife" },
    });
    db.transferAsResident("u1", {
      houseId: "h1",
      previousHeadMemberId: null,
      newHeadMemberId: "m1",
      previousHeadNewRelation: null,
      expectedPreviousHeadRowVersion: null,
      expectedNewHeadRowVersion: 1,
      expectedDetailsRowVersion: 1,
    });
    assert.equal(db.members.get("m1")!.relation, "Head");
    assert.equal(db.members.get("m2")!.relation, "Wife");
  }

  // 4. Newly added member as Head allowed in approved when truly headless, blocked via UPDATE
  {
    const db = new InMemoryHeadTransferDatabase();
    db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
    db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Hameed", expected_member_count: 2, row_version: 1 });
    db.members.set("m-child", { id: "m-child", house_id: "h1", full_name: "Bilal", gender: "Male", relation: "Son", row_version: 1 });
    db.householdUsers.set("u1", "h1");

    // Unlocked Relation to Head: when approved household is truly headless, UPDATE can promote m-child directly to Head
    const promoted = db.autosaveMemberAsResident("u1", {
      houseId: "h1",
      memberId: "m-child",
      isUpdate: true,
      expectedRowVersion: 1,
      payload: { relation: "Head" },
    });
    assert.equal(promoted.relation, "Head");
    assert.equal(db.details.get("d1")!.head_name, "Bilal");
    // Demote m-child back -> Son clears head_name and leaves household headless again for next assertion
    const demoted = db.autosaveMemberAsResident("u1", {
      houseId: "h1",
      memberId: "m-child",
      isUpdate: true,
      expectedRowVersion: 2,
      payload: { relation: "Son" },
    });
    assert.equal(demoted.relation, "Son");
    assert.equal(db.details.get("d1")!.head_name, null);
    assert.equal(db.details.get("d1")!.expected_member_count, 2);

    // Brand-new Head INSERT works cleanly in approved
    const inserted = db.autosaveMemberAsResident("u1", {
      houseId: "h1",
      memberId: "m-head-new",
      isUpdate: false,
      payload: { full_name: "Hameed", gender: "Male", relation: "Head" },
    });
    assert.equal(inserted.relation, "Head");
  }
});

Deno.test("20261210120000 migration SQL enforces legacy hea transition trigger, audit constraint, RPC guards, completeness, and lifecycle gates", async () => {
  const sql = await readHeaHardeningMigrationSql();

  // Trigger ordered before trg_z_members_autosave_metadata
  assert.equal(
    sql.includes("create trigger trg_y_enforce_member_relation_not_legacy_hea"),
    true,
  );
  assert.equal(
    sql.includes("before insert or update on public.members"),
    true,
  );
  assert.equal(/add constraint\s+[^\s]+\s+check\s*\(/i.test(sql) && sql.includes(") not valid;"), true);
  assert.equal(
    sql.includes("pg_catalog.lower(pg_catalog.btrim(previous_head_new_relation)) not in ('head', 'hea')"),
    true,
  );

  // All 9 hardened RPCs/helpers updated securely with SECURITY DEFINER + empty search_path
  for (const fnName of [
    "public.enforce_member_relation_not_legacy_hea",
    "public.compute_household_completeness",
    "public.transfer_household_head_internal",
    "public.autosave_member",
    "public.insert_legacy_approved_member_internal",
    "public.staff_designate_approved_existing_head",
    "public.submit_household_for_approval",
    "public.staff_submit_household",
    "public.staff_approve_household",
    "public.staff_reconcile_legacy_expected_member_count",
  ]) {
    assert.equal(sql.includes(`create or replace function ${fnName}`), true);
  }
  assert.equal(sql.match(/security definer\s+set search_path = ''/g)?.length, 9);
  assert.equal(sql.includes("'legacy_head_relation'"), true);
  assert.equal(sql.includes("delete_member_safely"), true);
  assert.equal(sql.includes("idx_members_one_head_per_house"), true);
  assert.equal(/pg_catalog\s*\.\s*(greatest|least|position)\s*\(/i.test(sql), false);
});

Deno.test("Simulator verifies coexistence rejection, demotion-to-hea rejection, and non-double-counted incomplete hea state", () => {
  const db = new InMemoryHeadTransferDatabase();
  db.houses.set("h1", { id: "h1", mahall_house_number: "101", status: "approved", is_approved: true });
  db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Sulaiman", expected_member_count: 3, row_version: 1 });
  db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Sulaiman", gender: "Male", relation: "Head", row_version: 1 });
  db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Fathima", gender: "Female", relation: "hea", row_version: 1 });
  db.members.set("m3", { id: "m3", house_id: "h1", full_name: "Bilal", gender: "Male", relation: "Son", row_version: 1 });
  db.householdUsers.set("u1", "h1");

  // Resident cannot insert 'hea' or transition 'Son' -> 'hea'
  assert.throws(
    () =>
      db.autosaveMemberAsResident("u1", {
        houseId: "h1",
        memberId: "m4",
        isUpdate: false,
        payload: { full_name: "New", gender: "Male", relation: " Hea " },
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "22023",
  );
  assert.throws(
    () =>
      db.autosaveMemberAsResident("u1", {
        houseId: "h1",
        memberId: "m3",
        isUpdate: true,
        expectedRowVersion: 1,
        payload: { relation: "hea" },
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "22023",
  );

  // Editing unrelated fields on pre-existing 'hea' row succeeds
  const edited = db.autosaveMemberAsResident("u1", {
    houseId: "h1",
    memberId: "m2",
    isUpdate: true,
    expectedRowVersion: 1,
    payload: { full_name: "Fathima Beevi", relation: "hea" },
  });
  assert.equal(edited.full_name, "Fathima Beevi");
  assert.equal(edited.row_version, 2);

  // Transfer blocked while 'Head' + 'hea' coexist
  assert.throws(
    () =>
      db.transferAsResident("u1", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m3",
        previousHeadNewRelation: "Father",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "P0004" && err.message.includes('has both a Household Head'),
  );

  // Resolving m2 -> Wife unlocks normal transfer while still blocking demotion to 'hea'
  db.autosaveMemberAsResident("u1", {
    houseId: "h1",
    memberId: "m2",
    isUpdate: true,
    expectedRowVersion: 2,
    payload: { relation: "Wife" },
  });
  assert.throws(
    () =>
      db.transferAsResident("u1", {
        houseId: "h1",
        previousHeadMemberId: "m1",
        newHeadMemberId: "m3",
        previousHeadNewRelation: " hea ",
        expectedPreviousHeadRowVersion: 1,
        expectedNewHeadRowVersion: 1,
        expectedDetailsRowVersion: 1,
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "22023",
  );

  const okTransfer = db.transferAsResident("u1", {
    houseId: "h1",
    previousHeadMemberId: "m1",
    newHeadMemberId: "m3",
    previousHeadNewRelation: "Father",
    expectedPreviousHeadRowVersion: 1,
    expectedNewHeadRowVersion: 1,
    expectedDetailsRowVersion: 1,
  });
  assert.equal(okTransfer.operation_type, "transfer");
  assert.equal(db.members.get("m1")!.relation, "Father");
  assert.equal(db.members.get("m3")!.relation, "Head");
});

Deno.test("SQL simulation: free-typing Head demotion/promotion and staffUpdateMemberSafely preserve uniqueness and counts", () => {
  const db = new InMemoryHeadTransferDatabase();
  db.houses.set("h1", { id: "h1", mahall_house_number: "901", status: "approved", is_approved: true });
  db.details.set("d1", { id: "d1", house_id: "h1", head_name: "Rashid", expected_member_count: 3, row_version: 1 });
  db.members.set("m1", { id: "m1", house_id: "h1", full_name: "Rashid", gender: "Male", relation: "Head", row_version: 1 });
  db.members.set("m2", { id: "m2", house_id: "h1", full_name: "Salma", gender: "Female", relation: "Wife", row_version: 1 });
  db.householdUsers.set("u1", "h1");
  db.committeeMembers.set("admin-1", { user_id: "admin-1", role: "admin", is_active: true });
  db.committeeMembers.set("comm-1", { user_id: "comm-1", role: "committee", is_active: true });

  // Staff Admin demotes Head -> Late without deleting member record or changing expected_member_count
  const demoted = db.staffUpdateMemberSafely("admin-1", {
    houseId: "h1",
    memberId: "m1",
    expectedRowVersion: 1,
    updates: { relation: "Late" },
  });
  assert.equal(demoted.relation, "Late");
  assert.equal(demoted.full_name, "Rashid");
  assert.equal(db.details.get("d1")!.head_name, null);
  assert.equal(db.details.get("d1")!.expected_member_count, 3);

  // Committee promotes m2 -> Head now that household is headless
  const promoted = db.staffUpdateMemberSafely("comm-1", {
    houseId: "h1",
    memberId: "m2",
    expectedRowVersion: 1,
    updates: { relation: "head" },
  });
  assert.equal(promoted.relation, "Head");
  assert.equal(db.details.get("d1")!.head_name, "Salma");
  assert.equal(db.details.get("d1")!.expected_member_count, 3);

  // Duplicate Head blocked with 23505
  assert.throws(
    () =>
      db.staffUpdateMemberSafely("admin-1", {
        houseId: "h1",
        memberId: "m1",
        expectedRowVersion: 2,
        updates: { relation: "Head" },
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "23505",
  );

  // Stale row_version rejected with 40001
  assert.throws(
    () =>
      db.staffUpdateMemberSafely("admin-1", {
        houseId: "h1",
        memberId: "m1",
        expectedRowVersion: 99,
        updates: { relation: "Father" },
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "40001",
  );

  // Resident cannot execute staff RPC (42501)
  assert.throws(
    () =>
      db.staffUpdateMemberSafely("u1", {
        houseId: "h1",
        memberId: "m1",
        expectedRowVersion: 2,
        updates: { relation: "Father" },
      }),
    (err: unknown) => err instanceof SimDbError && err.code === "42501",
  );
});
