import { json } from "../_shared/http.ts";
import { serviceDb, callerUserId } from "../_shared/db.ts";
import { resolveTier } from "../_shared/tier.ts";
import type { Env } from "../_shared/db.ts";

export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const uid = await callerUserId(request, db);
  if (!uid) return json({ tier: "anon", caps: [], memberId: null, isAdmin: false, isOfficer: false });

  const caller = await resolveTier(db, uid);
  return json({
    tier: caller.tier,
    caps: [...caller.caps].sort(),
    memberId: caller.memberId,
    isAdmin: caller.isAdmin,
    isOfficer: caller.isOfficer,
  });
};
