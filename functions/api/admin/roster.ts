import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

// GET /api/admin/roster            every member except test rows
//     ?test=1                      include test rows
//     ?active_only=1               leave out inactive members
export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  const params = new URL(request.url).searchParams;
  let query = db
    .from("members")
    .select("id, first_name, last_name, roadname, email, is_active, is_test, is_admin, current_patch_status_id");
  if (params.get("test") !== "1") query = query.eq("is_test", false);
  if (params.get("active_only") === "1") query = query.eq("is_active", true);

  const { data: members, error: e1 } = await query.order("last_name").order("first_name");
  if (e1) return json({ error: "roster lookup failed" }, 500);

  const { data: statuses, error: e2 } = await db.from("patch_status").select("id, name");
  if (e2) return json({ error: "status lookup failed" }, 500);
  const statusName = new Map((statuses ?? []).map((s) => [s.id, s.name]));

  return json({
    members: (members ?? []).map((m) => ({
      ...m,
      status: statusName.get(m.current_patch_status_id) ?? null,
    })),
  });
};
