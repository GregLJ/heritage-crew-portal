import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";
import { readContact } from "../../_shared/member-contact.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// GET /api/admin/member?id=<uuid>
export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  const id = new URL(request.url).searchParams.get("id") ?? "";
  if (!UUID.test(id)) return json({ error: "id must be a uuid" }, 400);

  const { data: member, error: e1 } = await db
    .from("members").select("*").eq("id", id).maybeSingle();
  if (e1) return json({ error: "member lookup failed" }, 500);
  if (!member) return json({ error: "not found" }, 404);

  const contact = await readContact(db, id);
  if (!contact) return json({ error: "contact details lookup failed" }, 500);

  const { data: patches, error: e2 } = await db
    .from("member_patch_history").select("*").eq("member_id", id)
    .order("effective_date").order("created_at");
  if (e2) return json({ error: "patch history lookup failed" }, 500);

  const { data: statuses, error: e3 } = await db.from("patch_status").select("id, name");
  if (e3) return json({ error: "status lookup failed" }, 500);
  const statusName = new Map((statuses ?? []).map((s) => [s.id, s.name]));

  const patch_history = (patches ?? []).map((p) => ({
    ...p,
    status: statusName.get(p.patch_status_id) ?? null,
  }));

  const status = statusName.get(member.current_patch_status_id) ?? null;

  // officer_positions.member_id is the office holder. The table's other link to
  // members, vote_override_recorded_by, is whoever recorded a vote override.
  const { data: offices, error: e4 } = await db
    .from("officer_positions").select("*").eq("member_id", id).order("start_date");
  const { data: types, error: e5 } = await db
    .from("officer_position_types").select("id, title").order("sort_order").order("title");
  if (e4 || e5) {
    return json({
      member, contact, status, patch_history, officer_history: null, position_types: [],
      officer_history_note: "The officer position tables could not be read.",
    });
  }
  const title = new Map((types ?? []).map((t) => [t.id, t.title]));
  const officer_history = (offices ?? []).map((o) => ({
    ...o,
    title: title.get(o.position_type_id) ?? null,
  }));

  return json({ member, contact, status, patch_history, officer_history, position_types: types ?? [] });
};
