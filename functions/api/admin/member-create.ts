import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";
import { isRealDate, parseGroups, trimText } from "../../_shared/member-validation.ts";

const OPTIONAL_TEXT = ["roadname", "email", "phone", "notes"] as const;
const OPTIONAL_DATES = ["date_joined", "date_of_birth"] as const;

/** Escapes LIKE wildcards, so ilike means "equal, ignoring case". */
const literal = (value: string) => value.replace(/[\\%_]/g, "\\$&");

// POST /api/admin/member-create — every new member starts as "Friend of".
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let raw: unknown;
  try { raw = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const body = (raw ?? {}) as Record<string, unknown>;

  const text = new Map<string, string | null>();
  for (const key of ["first_name", "last_name"]) {
    const value = trimText(body[key]);
    if (value === null) return json({ error: `${key} is required` }, 400);
    text.set(key, value);
  }
  for (const key of [...OPTIONAL_TEXT, ...OPTIONAL_DATES]) {
    const value = body[key] ?? null;
    if (value !== null && typeof value !== "string") return json({ error: `${key} must be text` }, 400);
    text.set(key, trimText(value));
  }
  for (const key of OPTIONAL_DATES) {
    const value = text.get(key);
    if (value && !isRealDate(value)) return json({ error: `${key} must be a date (YYYY-MM-DD)` }, 400);
  }
  // Phone is the only one of the shared groups this form has.
  const groups = parseGroups({ phone: { phone_number: text.get("phone") ?? null } });
  if (typeof groups === "string") return json({ error: groups }, 400);
  if (body.confirmDuplicate !== undefined && typeof body.confirmDuplicate !== "boolean") {
    return json({ error: "confirmDuplicate must be true or false" }, 400);
  }
  const firstName = text.get("first_name")!;
  const lastName = text.get("last_name")!;
  const email = text.get("email") ?? null;

  if (email) {
    const { data, error } = await db.from("members").select("id").ilike("email", literal(email)).limit(1);
    if (error) return json({ error: "lookup failed" }, 500);
    if (data.length > 0) return json({ error: "duplicate_email" }, 409);
  }
  if (body.confirmDuplicate !== true) {
    const { data, error } = await db.from("members").select("id")
      .ilike("first_name", literal(firstName)).ilike("last_name", literal(lastName)).limit(1);
    if (error) return json({ error: "lookup failed" }, 500);
    if (data.length > 0) {
      return json({ error: "duplicate_name", message: "A member with that name exists." }, 409);
    }
  }

  // Only the arguments this form handles are sent. A null would override the
  // function's own default (dues_exempt false, phone label "Mobile", and so on).
  const { data, error } = await db.rpc("onboarding_new_member", {
    p_first_name: firstName,
    p_last_name: lastName,
    p_roadname: text.get("roadname") ?? null,
    p_email: email,
    p_date_of_birth: text.get("date_of_birth") ?? null,
    p_date_joined: text.get("date_joined") ?? new Date().toISOString().slice(0, 10),
    p_patch_status: "Friend of",
    p_phone_number: text.get("phone") ?? null,
    p_notes: text.get("notes") ?? null,
    p_recorded_by: caller.memberId,
  });
  if (error) {
    if (error.code === "23505") return json({ error: "duplicate_email" }, 409);
    // Postgres class 22 is a bad value (too long, for example); 23 is a broken constraint.
    if (/^2[23]/.test(error.code ?? "")) return json({ error: "one of the values is not valid" }, 400);
    return json({ error: "create failed" }, 500);
  }
  const result = data as { success?: unknown; error?: unknown; member_id?: unknown } | null;
  if (result?.success !== true) {
    return json({ error: typeof result?.error === "string" ? result.error : "create failed" }, 400);
  }
  return json({ ok: true, member_id: result.member_id });
};
