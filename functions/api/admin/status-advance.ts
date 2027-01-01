import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Seniority is this order and nothing else. patch_status.rank_order is for display.
// public/index.html has a copy for its dropdown; this one decides.
const LADDER = ["Friend of", "Supporter", "Hangaround", "Prospect", "Full Patch", "Retired"];

const DATE_COLUMN: Record<string, string | null> = {
  "Friend of": null,
  "Supporter": "supporter_date",
  "Hangaround": "hangaround_date",
  "Prospect": "prospect_date",
  "Full Patch": "full_patch_date",
  "Retired": "retired_date",
};

// Minimum days at the current status. Friend of > Supporter has none.
const MIN_DAYS: Record<string, number> = {
  "Supporter>Hangaround": 30,
  "Hangaround>Prospect": 30,
  "Prospect>Full Patch": 300,
  "Full Patch>Retired": 3650,
};
// Prospect > Full Patch for someone who came back from retirement as a Prospect.
const RETURNING_PROSPECT_DAYS = 180;

const RETIREMENT_TYPES = ["Medical", "Tenured", "Normal"];

function isDate(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const d = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === value;
}

function addDays(date: string, days: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

// POST /api/admin/status-advance — records a decision the members already made.
// Only ever called by an admin pressing the button (CLAUDE.md rule 1).
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let raw: unknown;
  try { raw = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const { memberId, toStatus, effectiveDate, note, acknowledge, retirementType } = (raw ?? {}) as Record<string, unknown>;
  if (typeof memberId !== "string" || !UUID.test(memberId)) return json({ error: "memberId must be a uuid" }, 400);
  if (typeof toStatus !== "string") return json({ error: "toStatus is required" }, 400);
  if (!isDate(effectiveDate)) return json({ error: "effectiveDate must be a date (YYYY-MM-DD)" }, 400);
  if (note !== undefined && note !== null && typeof note !== "string") return json({ error: "note must be text" }, 400);
  if (acknowledge !== undefined && typeof acknowledge !== "boolean") {
    return json({ error: "acknowledge must be true or false" }, 400);
  }
  if (toStatus === "Retired" && !RETIREMENT_TYPES.includes(retirementType as string)) {
    return json({ error: "retirement type required" }, 400);
  }

  const { data: statuses, error: e1 } = await db.from("patch_status").select("id, name");
  if (e1) return json({ error: "status lookup failed" }, 500);
  const { data: member, error: e2 } = await db
    .from("members").select("*").eq("id", memberId).maybeSingle();
  if (e2) return json({ error: "member lookup failed" }, 500);
  if (!member) return json({ error: "not found" }, 404);

  const current = statuses.find((s) => s.id === member.current_patch_status_id);
  const target = statuses.find((s) => s.name === toStatus);
  const currentIndex = LADDER.indexOf(current?.name);
  const targetIndex = LADDER.indexOf(toStatus);
  if (!current || currentIndex < 0) return json({ error: "the member's current status is unknown" }, 400);
  if (!target || targetIndex < 0) return json({ error: "unknown status" }, 400);
  if (targetIndex <= currentIndex) return json({ error: "must_advance_forward" }, 409);
  // One step at a time, so no waiting period can be skipped.
  if (targetIndex !== currentIndex + 1) return json({ error: "one_step_only" }, 409);

  const currentColumn = DATE_COLUMN[current.name];
  const since: string | null = currentColumn ? member[currentColumn] : null;

  // Open history rows are closed on effectiveDate, so none may start after it.
  // Checked before anything is written, because the writes are not one transaction.
  const { data: open, error: e3 } = await db
    .from("member_patch_history").select("effective_date").eq("member_id", memberId).is("end_date", null);
  if (e3) return json({ error: "history lookup failed" }, 500);
  if ((since && effectiveDate < since) || open.some((h) => effectiveDate < h.effective_date)) {
    return json({ error: "effective date is before the current status date" }, 400);
  }

  const returningProspect = current.name === "Prospect"
    && member.came_out_of_retirement_date !== null
    && member.prospect_date === member.came_out_of_retirement_date;
  const minDays = returningProspect ? RETURNING_PROSPECT_DAYS : MIN_DAYS[`${current.name}>${target.name}`];
  if (since && minDays !== undefined && acknowledge !== true) {
    const eligibleOn = addDays(since, minDays);
    if (effectiveDate < eligibleOn) return json({ error: "not_eligible_yet", eligibleOn }, 409);
  }

  // a. The member row, only if the status is still the one checked above.
  const changes: Record<string, unknown> = { current_patch_status_id: target.id };
  const targetColumn = DATE_COLUMN[target.name];
  if (targetColumn) changes[targetColumn] = effectiveDate;
  if (target.name === "Retired") changes.retirement_type = retirementType;
  const { data: updated, error: e4 } = await db
    .from("members").update(changes)
    .eq("id", memberId).eq("current_patch_status_id", current.id)
    .select("*").maybeSingle();
  if (e4) return json({ error: "status update failed; nothing was changed" }, 500);
  if (!updated) return json({ error: "the member's status changed in the meantime; reload and check" }, 409);

  // b. Close the open history row.
  const { error: e5 } = await db
    .from("member_patch_history").update({ end_date: effectiveDate })
    .eq("member_id", memberId).is("end_date", null);
  if (e5) return json({ error: "the status was changed, but its history was not updated" }, 500);

  // c. Open the new one.
  const { error: e6 } = await db.from("member_patch_history").insert({
    member_id: memberId,
    patch_status_id: target.id,
    effective_date: effectiveDate,
    end_date: null,
    notes: note?.trim() || null,
  });
  if (e6) return json({ error: "the status was changed, but the new history entry was not added" }, 500);

  const { data: history, error: e7 } = await db
    .from("member_patch_history").select("*").eq("member_id", memberId)
    .order("effective_date").order("created_at");
  if (e7) return json({ error: "the change was saved, but the history could not be read back" }, 500);

  return json({ ok: true, member: updated, history });
};
