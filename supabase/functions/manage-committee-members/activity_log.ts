// manage-committee-members/activity_log.ts
// Fail-soft, append-only Committee Activity Tracking helper & Admin-only reader.

import type {
  JsonErrFn,
  JsonOkFn,
  StaffAuthUserLike,
  StaffCallerRow,
} from "./head_transfer.ts";

export type ActivityCategory = "household" | "member" | "account" | "export";

export interface CommitteeActivityEntry {
  category: ActivityCategory;
  action: string;
  summary: string;
  target_type?: string | null;
  target_id?: string | null;
  target_label?: string | null;
  metadata?: Record<string, unknown>;
}

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const VALID_CATEGORIES = new Set<string>([
  "household",
  "member",
  "account",
  "export",
]);

const VALID_ACTOR_ROLES = new Set<string>(["committee", "admin"]);

const FORBIDDEN_KEY_SUBSTRINGS = [
  "password",
  "code",
  "hash",
  "salt",
  "token",
  "secret",
  "answer",
  "disease",
  "cancer",
  "kidney",
  "bedridden",
  "disability",
  "health",
] as const;

const MAX_METADATA_KEYS = 24;
const MAX_ARRAY_ITEMS = 32;
const MAX_STRING_LENGTH = 200;
const MAX_SUMMARY_LENGTH = 300;
const MAX_LABEL_LENGTH = 160;
const MAX_DEPTH = 4;

function isForbiddenKey(key: string): boolean {
  const lower = key.toLowerCase();
  return FORBIDDEN_KEY_SUBSTRINGS.some((sub) => lower.includes(sub));
}

function truncateText(value: string, maxLen: number): string {
  const trimmed = value.trim();
  if (trimmed.length <= maxLen) return trimmed;
  return `${trimmed.slice(0, maxLen - 1)}…`;
}

function sanitizeValue(value: unknown, depth: number): unknown {
  if (value === null || value === undefined) return null;
  if (typeof value === "boolean") return value;
  if (typeof value === "number") {
    return Number.isFinite(value) ? value : null;
  }
  if (typeof value === "string") {
    return truncateText(value, MAX_STRING_LENGTH);
  }
  if (depth >= MAX_DEPTH) {
    return null;
  }
  if (Array.isArray(value)) {
    const cleaned: unknown[] = [];
    for (const item of value.slice(0, MAX_ARRAY_ITEMS)) {
      if (typeof item === "string" && isForbiddenKey(item)) {
        continue;
      }
      cleaned.push(sanitizeValue(item, depth + 1));
    }
    return cleaned;
  }
  if (typeof value === "object") {
    return sanitizeObject(value as Record<string, unknown>, depth + 1);
  }
  return null;
}

function sanitizeObject(
  input: Record<string, unknown>,
  depth: number,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  let count = 0;
  for (const [key, val] of Object.entries(input)) {
    if (count >= MAX_METADATA_KEYS) break;
    if (isForbiddenKey(key)) continue;
    if (val === undefined) continue;
    result[key] = sanitizeValue(val, depth);
    count++;
  }
  return result;
}

/**
 * Recursively strips any forbidden secret or sensitive health keys and caps
 * nesting depth, key counts, array lengths, and string lengths so activity
 * metadata stays compact, safe, and free of secrets or health payloads.
 */
export function sanitizeActivityMetadata(
  input: unknown,
): Record<string, unknown> {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    return {};
  }
  return sanitizeObject(input as Record<string, unknown>, 0);
}

/**
 * Fail-soft insert into `public.committee_activity_logs` using trusted
 * server-side caller identity. Never throws and never blocks a staff action.
 */
export async function recordCommitteeActivity(
  // deno-lint-ignore no-explicit-any
  adminClient: any,
  caller: StaffCallerRow,
  callerUser: StaffAuthUserLike,
  entry: CommitteeActivityEntry,
): Promise<void> {
  try {
    if (!callerUser?.id || !caller?.role) {
      return;
    }
    const actorRole = caller.role === "admin" ? "admin" : "committee";
    const actorName = truncateText(
      typeof caller.name === "string" && caller.name.trim()
        ? caller.name
        : actorRole === "admin"
        ? "Admin"
        : "Committee Member",
      MAX_LABEL_LENGTH,
    );
    const summary = truncateText(entry.summary, MAX_SUMMARY_LENGTH);
    if (!summary || !entry.action.trim()) {
      return;
    }
    const targetType =
      typeof entry.target_type === "string" && entry.target_type.trim()
        ? truncateText(entry.target_type, 64)
        : null;
    const targetId =
      typeof entry.target_id === "string" && entry.target_id.trim()
        ? truncateText(entry.target_id, 128)
        : null;
    const targetLabel =
      typeof entry.target_label === "string" && entry.target_label.trim()
        ? truncateText(entry.target_label, MAX_LABEL_LENGTH)
        : null;

    const { error } = await adminClient
      .from("committee_activity_logs")
      .insert({
        actor_committee_member_id:
          typeof caller.id === "string" && caller.id.trim() ? caller.id : null,
        actor_user_id: callerUser.id,
        actor_name: actorName,
        actor_role: actorRole,
        category: entry.category,
        action: truncateText(entry.action, 80),
        summary,
        target_type: targetType,
        target_id: targetId,
        target_label: targetLabel,
        metadata: sanitizeActivityMetadata(entry.metadata ?? {}),
      });

    if (error) {
      console.error("committee_activity_logs insert error:", {
        action: entry.action,
        code: error.code ?? "unknown",
      });
    }
  } catch (err) {
    console.error("committee_activity_logs unexpected error:", {
      action: entry.action,
      error: err instanceof Error ? err.message : "unknown_error",
    });
  }
}

function sanitizeSearchTerm(raw: string): string {
  return raw
    .trim()
    .slice(0, 100)
    .replaceAll("%", "")
    .replaceAll("_", "")
    .replaceAll(",", "")
    .replaceAll("(", "")
    .replaceAll(")", "")
    .replaceAll("\\", "")
    .replaceAll('"', "");
}

/**
 * Admin-only paginated reader for `public.committee_activity_logs`.
 * Strictly rejects non-Admin callers with HTTP 403.
 */
export async function handleListCommitteeActivityLogs(
  // deno-lint-ignore no-explicit-any
  adminClient: any,
  params: {
    isAdmin: boolean;
    body: Record<string, unknown>;
    jsonOk: JsonOkFn;
    jsonErr: JsonErrFn;
  },
): Promise<Response> {
  const { isAdmin, body, jsonOk, jsonErr } = params;
  if (!isAdmin) {
    return jsonErr("Forbidden: Admin access required.", 403);
  }

  const rawCategory =
    typeof body.category === "string" ? body.category.trim().toLowerCase() : "all";
  if (rawCategory !== "all" && !VALID_CATEGORIES.has(rawCategory)) {
    return jsonErr(
      "Invalid 'category'. Valid: all | household | member | account | export",
      400,
    );
  }

  const rawActorRole =
    typeof body.actor_role === "string"
      ? body.actor_role.trim().toLowerCase()
      : "all";
  if (rawActorRole !== "all" && !VALID_ACTOR_ROLES.has(rawActorRole)) {
    return jsonErr("Invalid 'actor_role'. Valid: all | committee | admin", 400);
  }

  const rawActorUserId =
    typeof body.actor_user_id === "string" ? body.actor_user_id.trim() : "";
  if (rawActorUserId && !UUID_RE.test(rawActorUserId)) {
    return jsonErr("'actor_user_id' must be a valid UUID", 400);
  }

  const rawSearch = typeof body.search === "string" ? body.search : "";
  const sanitizedSearch = sanitizeSearchTerm(rawSearch);

  const requestedLimit =
    typeof body.limit === "number" && Number.isInteger(body.limit)
      ? body.limit
      : 30;
  const limit = Math.min(Math.max(requestedLimit, 1), 100);

  const requestedOffset =
    typeof body.offset === "number" && Number.isInteger(body.offset)
      ? body.offset
      : 0;
  const offset = Math.max(requestedOffset, 0);

  try {
    let query = adminClient
      .from("committee_activity_logs")
      .select(
        "id, actor_committee_member_id, actor_user_id, actor_name, actor_role, category, action, summary, target_type, target_id, target_label, metadata, created_at",
        { count: "exact" },
      )
      .order("created_at", { ascending: false })
      .order("id", { ascending: false })
      .range(offset, offset + limit - 1);

    if (rawCategory !== "all") {
      query = query.eq("category", rawCategory);
    }
    if (rawActorRole !== "all") {
      query = query.eq("actor_role", rawActorRole);
    }
    if (rawActorUserId) {
      query = query.eq("actor_user_id", rawActorUserId);
    }
    if (sanitizedSearch) {
      const pattern = `%${sanitizedSearch}%`;
      query = query.or(
        `summary.ilike.${pattern},actor_name.ilike.${pattern},target_label.ilike.${pattern},action.ilike.${pattern}`,
      );
    }

    const [
      { data: logs, error: logsErr, count },
      { data: actors, error: actorsErr },
    ] = await Promise.all([
      query,
      adminClient
        .from("committee_members")
        .select("id, user_id, name, role, is_active")
        .order("name", { ascending: true }),
    ]);

    if (logsErr) {
      console.error("list_committee_activity_logs query error:", logsErr.code);
      return jsonErr("Failed to retrieve activity logs", 500);
    }
    if (actorsErr) {
      console.error(
        "list_committee_activity_logs actors error:",
        actorsErr.code,
      );
      return jsonErr("Failed to retrieve staff actor list", 500);
    }

    const rows = Array.isArray(logs) ? logs : [];
    const totalCount = typeof count === "number" ? count : rows.length;
    const hasMore = offset + rows.length < totalCount;

    return jsonOk({
      logs: rows,
      total_count: totalCount,
      has_more: hasMore,
      actors: Array.isArray(actors) ? actors : [],
    });
  } catch (err) {
    console.error(
      "list_committee_activity_logs unexpected error:",
      err instanceof Error ? err.message : "unknown_error",
    );
    return jsonErr("Failed to retrieve activity logs", 500);
  }
}
