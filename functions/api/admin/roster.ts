import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";
import { eligibleOn } from "../../_shared/eligibility.ts";

// The date a member reached each status. Friends of the club have no status date.
const TENURE_COLUMN = {
  "Friend of": "date_joined",
  "Supporter": "supporter_date",
  "Hangaround": "hangaround_date",
  "Prospect": "prospect_date",
  "Full Patch": "full_patch_date",
  "Retired": "retired_date",
} as const;

// Ascending, with missing values last.
function compare<T extends number | string>(a: T | null, b: T | null): number {
  if (a === b) return 0;
  if (a === null) return 1;
  if (b === null) return -1;
  return a < b ? -1 : 1;
}

// GET /api/admin/roster            every member except test rows
//     ?test=1                      include test rows
//     ?active_only=1               leave out inactive members
// Order: official officers by position, then patch status, then longest at that
// status, then name. sort_order and rank_order are for display only, never access.
export const onRequestGet: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  const params = new URL(request.url).searchParams;
  let query = db
    .from("members")
    .select("id, first_name, last_name, roadname, email, is_active, is_test, is_admin, current_patch_status_id, date_joined, supporter_date, hangaround_date, prospect_date, full_patch_date, retired_date");
  if (params.get("test") !== "1") query = query.eq("is_test", false);
  if (params.get("active_only") === "1") query = query.eq("is_active", true);

  const { data: members, error: e1 } = await query.order("last_name").order("first_name");
  if (e1) return json({ error: "roster lookup failed" }, 500);

  const { data: statuses, error: e2 } = await db.from("patch_status").select("id, name, rank_order");
  if (e2) return json({ error: "status lookup failed" }, 500);
  const statusById = new Map((statuses ?? []).map((s) => [s.id, s]));

  const { data: positions, error: e3 } = await db
    .from("officer_positions").select("member_id, position_type_id, is_acting").is("end_date", null);
  if (e3) return json({ error: "officer lookup failed" }, 500);
  const { data: types, error: e4 } = await db.from("officer_position_types").select("id, sort_order, title");
  if (e4) return json({ error: "officer lookup failed" }, 500);
  const typeById = new Map((types ?? []).map((t) => [t.id, t]));
  const held = (positions ?? []).map((p) => {
    const type = typeById.get(p.position_type_id);
    return {
      memberId: p.member_id as string,
      official: p.is_acting === false,
      order: (type?.sort_order ?? 999) as number, // 999 is the column's default
      title: `${type?.title ?? "Unknown position"}${p.is_acting ? " (acting)" : ""}`,
    };
  }).sort((a, b) => a.order - b.order);

  // Every open title is shown. Only official ones count for the order: an acting
  // officer sorts with their patch status.
  const titles = new Map<string, string[]>();
  const officerOrder = new Map<string, number>(); // the lowest, if someone holds several
  for (const h of held) {
    titles.set(h.memberId, [...(titles.get(h.memberId) ?? []), h.title]);
    if (h.official && !officerOrder.has(h.memberId)) officerOrder.set(h.memberId, h.order);
  }

  const rows = (members ?? []).map((m) => {
    const { date_joined, supporter_date, hangaround_date, prospect_date, full_patch_date, retired_date, ...shown } = m;
    const dates = { date_joined, supporter_date, hangaround_date, prospect_date, full_patch_date, retired_date };
    const status = statusById.get(m.current_patch_status_id);
    const column = TENURE_COLUMN[status?.name as keyof typeof TENURE_COLUMN];
    const since = (column ? dates[column] : null) as string | null;
    return {
      position: officerOrder.get(m.id) ?? null,
      rank: (status?.rank_order ?? null) as number | null,
      since,
      member: {
        ...shown,
        status: status?.name ?? null,
        title: titles.get(m.id)?.join(", ") ?? null,
        eligible_on: eligibleOn(status?.name ?? null, since), // for display only
      },
    };
  });
  // The query already put them in name order, and sort() keeps that order for ties.
  rows.sort((a, b) =>
    compare(a.position, b.position)
    || compare(a.rank, b.rank)
    || compare(a.since, b.since));

  return json({ members: rows.map((r) => r.member) });
};
