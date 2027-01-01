import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.access")) return json({ error: "forbidden" }, 403);

  let body: unknown;
  try { body = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const { memberId, authUserId } = (body ?? {}) as { memberId?: unknown; authUserId?: unknown };
  if (typeof memberId !== "string" || typeof authUserId !== "string"
      || !UUID.test(memberId) || !UUID.test(authUserId)) {
    return json({ error: "memberId and authUserId must be uuids" }, 400);
  }

  // the auth user must exist
  const { data: au, error: e1 } = await db.auth.admin.getUserById(authUserId);
  if (e1 || !au?.user) return json({ error: "auth user not found" }, 404);

  // must not already be linked to another member
  const { data: existing, error: e2 } = await db
    .from("members").select("id").eq("auth_user_id", authUserId).maybeSingle();
  if (e2) return json({ error: "lookup failed" }, 500);
  if (existing) return json({ error: "that login is already linked to another member" }, 409);

  // link, only if the member has no login yet
  const { data: updated, error: e3 } = await db
    .from("members")
    .update({ auth_user_id: authUserId })
    .eq("id", memberId)
    .is("auth_user_id", null)
    .select("id, first_name, last_name")
    .maybeSingle();
  if (e3) return json({ error: "update failed" }, 500);
  if (!updated) return json({ error: "member not found or already has a login" }, 409);

  return json({ ok: true, member: updated, authUserId });
};
