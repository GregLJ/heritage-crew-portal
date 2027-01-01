import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

// The only columns "update" may write. Never add is_admin, is_test,
// current_patch_status_id or auth_user_id here.
const EDITABLE = new Map<string, { type: "text" | "date" | "boolean"; required?: true }>([
  ["first_name", { type: "text", required: true }],
  ["last_name", { type: "text", required: true }],
  ["roadname", { type: "text" }],
  ["email", { type: "text" }],
  ["date_of_birth", { type: "date" }],
  ["date_joined", { type: "date", required: true }],
  ["dues_exempt", { type: "boolean" }],
  ["dues_exemption_reason", { type: "text" }],
  ["is_active", { type: "boolean" }],
]);

/** Returns what is wrong with the fields, or null when they are fine. */
function problem(fields: Record<string, unknown>): string | null {
  const entries = Object.entries(fields);
  if (entries.length === 0) return "fields is empty";
  for (const [key, value] of entries) {
    const rule = EDITABLE.get(key);
    if (!rule) return `field not allowed: ${key}`;
    if (rule.type === "boolean") {
      if (typeof value !== "boolean") return `${key} must be true or false`;
    } else if (value === null) {
      if (rule.required) return `${key} is required`;
    } else if (typeof value !== "string" || value.trim() === "") {
      return rule.required ? `${key} is required` : `${key} must be text, or null to clear it`;
    } else if (rule.type === "date" && !DATE.test(value)) {
      return `${key} must be a date (YYYY-MM-DD)`;
    }
  }
  return null;
}

// POST /api/admin/member-write
//   { action: "update", memberId, fields } | { action: "archive" | "restore", memberId }
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let body: unknown;
  try { body = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const { action, memberId, fields } =
    (body ?? {}) as { action?: unknown; memberId?: unknown; fields?: unknown };
  if (typeof memberId !== "string" || !UUID.test(memberId)) {
    return json({ error: "memberId must be a uuid" }, 400);
  }

  let changes: Record<string, unknown>;
  if (action === "archive") changes = { is_active: false };
  else if (action === "restore") changes = { is_active: true };
  else if (action === "update") {
    if (typeof fields !== "object" || fields === null || Array.isArray(fields)) {
      return json({ error: "fields must be an object" }, 400);
    }
    changes = fields as Record<string, unknown>;
    const wrong = problem(changes);
    if (wrong) return json({ error: wrong }, 400);
  } else return json({ error: "unknown action" }, 400);

  const { data: member, error } = await db
    .from("members").update(changes).eq("id", memberId).select("*").maybeSingle();
  if (error) {
    if (error.code === "23505") return json({ error: "that email is already used by another member" }, 409);
    // Postgres class 22 is a bad value (impossible date, too long); 23 is a broken constraint.
    if (/^2[23]/.test(error.code ?? "")) return json({ error: "one of the values is not valid" }, 400);
    return json({ error: "update failed" }, 500);
  }
  if (!member) return json({ error: "not found" }, 404);

  return json({ ok: true, member });
};
