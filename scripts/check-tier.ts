import { createClient } from "@supabase/supabase-js";
import { resolveTier } from "../functions/_shared/tier.ts";

const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SECRET_KEY;
if (!url || !key) {
  console.error("SUPABASE_URL / SUPABASE_SECRET_KEY missing from env");
  process.exit(1);
}

const authUserId = process.argv[2];
if (!authUserId) {
  console.error("usage: node --env-file=.dev.vars scripts/check-tier.ts <uuid>");
  process.exit(1);
}

const db = createClient(url, key, { auth: { persistSession: false } });
const caller = await resolveTier(db, authUserId);

console.log(JSON.stringify({
  tier: caller.tier,
  isAdmin: caller.isAdmin,
  isOfficer: caller.isOfficer,
  memberId: caller.memberId,
  patchStatusId: caller.patchStatusId,
  caps: [...caller.caps].sort(),
}, null, 2));
