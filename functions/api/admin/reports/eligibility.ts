import { json } from "../../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../../_shared/db.ts";
import { resolveTier, can } from "../../../_shared/tier.ts";
import { eligibleOn, nextStatus, statusDate } from "../../../_shared/eligibility.ts";

// GET /api/admin/reports/eligibility   when each active member may move up
//     ?today=YYYY-MM-DD                the date to count from; the page sends its own,
//                                      so evenings don't count as tomorrow. Default UTC.
// Leaves out test rows, inactive members and anyone with no next status.
// Soonest first, then by name; members with no status date come last.
export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  const today = new URL(request.url).searchParams.get("today") ?? new Date().toISOString().slice(0, 10);
  const todayMs = /^\d{4}-\d{2}-\d{2}$/.test(today) ? Date.parse(`${today}T00:00:00Z`) : NaN;
  if (Number.isNaN(todayMs)) return json({ error: "today must be a date (YYYY-MM-DD)" }, 400);

  const { data: members, error: e1 } = await db
    .from("members")
    .select("first_name, last_name, roadname, current_patch_status_id, date_joined, supporter_date, hangaround_date, prospect_date, full_patch_date, retired_date")
    .eq("is_active", true).eq("is_test", false)
    .order("last_name").order("first_name");
  if (e1) return json({ error: "member lookup failed" }, 500);
  const { data: statuses, error: e2 } = await db.from("patch_status").select("id, name");
  if (e2) return json({ error: "status lookup failed" }, 500);
  const statusName = new Map<number, string>((statuses ?? []).map((s) => [s.id, s.name]));

  const rows = (members ?? []).flatMap((m) => {
    const status = statusName.get(m.current_patch_status_id) ?? null;
    const next = nextStatus(status);
    if (!next) return [];
    const since = statusDate(status, m);
    const eligible = eligibleOn(status, since);
    const days = eligible ? Math.round((Date.parse(`${eligible}T00:00:00Z`) - todayMs) / 86_400_000) : null;
    return [{
      first_name: m.first_name,
      last_name: m.last_name,
      roadname: m.roadname,
      status,
      status_date: since,
      next_status: next,
      eligible_on: eligible,
      eligible_now: days !== null && days <= 0,
      days_until: days === null ? null : Math.max(days, 0),
    }];
  });
  // sort() keeps the query's name order for ties.
  const key = (r: { eligible_on: string | null }) => r.eligible_on ?? "9999-12-31";
  rows.sort((a, b) => key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0);

  return json({ today, members: rows });
};
