import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";
import { addNote, readContact, saveGroup } from "../../_shared/member-contact.ts";
import { GROUPS, isRealDate, parseGroups, trimText } from "../../_shared/member-validation.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// The only members columns "update" may write. Never add is_admin, is_test,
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

/** Checks the "fields" part of an update. Returns the clean values, or what is wrong. */
function parseFields(fields: object): Record<string, string | boolean | null> | string {
  const entries = Object.entries(fields) as [string, unknown][];
  if (entries.length === 0) return "fields is empty";
  const values: Record<string, string | boolean | null> = {};
  for (const [key, value] of entries) {
    const rule = EDITABLE.get(key);
    if (!rule) return `field not allowed: ${key}`;
    if (rule.type === "boolean") {
      if (typeof value !== "boolean") return `${key} must be true or false`;
      values[key] = value;
      continue;
    }
    const text = trimText(value);
    if (text === null) {
      if (rule.required) return `${key} is required`;
      if (value !== null) return `${key} must be text, or null to clear it`;
    } else if (rule.type === "date" && !isRealDate(text)) {
      return `${key} must be a date (YYYY-MM-DD)`;
    }
    values[key] = text;
  }
  return values;
}

// POST /api/admin/member-write
//   { action: "update", memberId, fields?, groups? } | { action: "archive" | "restore", memberId }
//   | { action: "add_note", memberId, note }
// fields are members columns. groups are phone, address, emergency and vehicle: each is
// sent whole, and one with every value null is removed. Notes can only be added.
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let body: unknown;
  try { body = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const { action, memberId, fields, groups, note } = (body ?? {}) as
    { action?: unknown; memberId?: unknown; fields?: unknown; groups?: unknown; note?: unknown };
  if (typeof memberId !== "string" || !UUID.test(memberId)) {
    return json({ error: "memberId must be a uuid" }, 400);
  }

  if (action === "add_note") {
    const text = trimText(note);
    if (text === null) return json({ error: "note is required" }, 400);
    const { data, error } = await addNote(db, memberId, text, caller.memberId);
    if (error?.code === "23503") return json({ error: "not found" }, 404); // no such member
    if (error) return json({ error: "the note could not be added" }, 500);
    return json({ ok: true, note: data });
  }

  let changes: Record<string, unknown> | null = null;
  let groupChanges: Exclude<ReturnType<typeof parseGroups>, string> = new Map();
  if (action === "archive") changes = { is_active: false };
  else if (action === "restore") changes = { is_active: true };
  else if (action === "update") {
    if (fields !== undefined || groups === undefined) {
      if (typeof fields !== "object" || fields === null || Array.isArray(fields)) {
        return json({ error: "fields must be an object" }, 400);
      }
      const parsed = parseFields(fields);
      if (typeof parsed === "string") return json({ error: parsed }, 400);
      changes = parsed;
    }
    if (groups !== undefined) {
      const parsed = parseGroups(groups);
      if (typeof parsed === "string") return json({ error: parsed }, 400);
      if (parsed.size === 0) return json({ error: "groups is empty" }, 400);
      groupChanges = parsed;
    }
  } else return json({ error: "unknown action" }, 400);

  // Everything is checked before the first write, because the writes are not one transaction.
  const before = groupChanges.size ? await readContact(db, memberId) : null;
  if (groupChanges.size && !before) return json({ error: "contact details lookup failed; nothing was changed" }, 500);

  const { data: member, error } = await (changes
    ? db.from("members").update(changes).eq("id", memberId).select("*").maybeSingle()
    : db.from("members").select("*").eq("id", memberId).maybeSingle());
  if (error) {
    if (error.code === "23505") return json({ error: "that email is already used by another member" }, 409);
    // Postgres class 22 is a bad value (impossible date, too long); 23 is a broken constraint.
    if (/^2[23]/.test(error.code ?? "")) return json({ error: "one of the values is not valid" }, 400);
    return json({ error: "update failed" }, 500);
  }
  if (!member) return json({ error: "not found" }, 404);
  if (!before) return json({ ok: true, member });

  const saved = changes ? ["name and email"] : [];
  for (const [name, values] of groupChanges) {
    const failed = await saveGroup(db, memberId, name, values, before.groups[name]?.id ?? null);
    if (failed) {
      const why = /^2[23]/.test(failed.code ?? "") ? "one of the values is not valid" : "the update failed";
      return json({
        error: `${GROUPS[name].label}: ${why}; ${saved.length ? `already saved: ${saved.join(", ")}` : "nothing was changed"}`,
        saved,
      }, 500);
    }
    saved.push(GROUPS[name].label);
  }

  const contact = await readContact(db, memberId);
  if (!contact) return json({ error: "the changes were saved, but could not be read back", saved }, 500);
  return json({ ok: true, member, contact });
};
