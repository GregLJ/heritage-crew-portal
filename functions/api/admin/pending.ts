import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.access")) return json({ error: "forbidden" }, 403);

  // auth user ids already linked to a member
  const { data: linked, error: e1 } = await db
    .from("members")
    .select("auth_user_id")
    .not("auth_user_id", "is", null);
  if (e1) return json({ error: "lookup failed" }, 500);
  const linkedIds = new Set((linked ?? []).map((r) => r.auth_user_id as string));

  // every auth user, paged
  const pending: { id: string; email: string | null; created_at: string }[] = [];
  const perPage = 200;
  for (let page = 1; page <= 50; page++) {
    const { data, error } = await db.auth.admin.listUsers({ page, perPage });
    if (error) return json({ error: "user list failed" }, 500);
    const users = data?.users ?? [];
    for (const u of users) {
      if (!linkedIds.has(u.id)) {
        pending.push({ id: u.id, email: u.email ?? null, created_at: u.created_at });
      }
    }
    if (users.length < perPage) break;
  }
  pending.sort((a, b) => a.created_at.localeCompare(b.created_at));

  // members with no login yet
  const { data: members, error: e2 } = await db
    .from("members")
    .select("id, first_name, last_name")
    .is("auth_user_id", null)
    .order("last_name")
    .order("first_name");
  if (e2) return json({ error: "member lookup failed" }, 500);

  return json({ pending, members: members ?? [] });
};
