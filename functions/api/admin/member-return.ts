import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Medical and Tenured come back as Full Patch and keep their tenure.
// Normal starts over as a Prospect.
const RETURNS_AS = new Map([
  ["Medical", "Full Patch"],
  ["Tenured", "Full Patch"],
  ["Normal", "Prospect"],
]);

function isDate(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const d = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === value;
}

// POST /api/admin/member-return — records a decision the members already made.
// Only ever called by an admin pressing the button (CLAUDE.md rule 1).
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let raw: unknown;
  try { raw = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const { memberId, returnDate, returnType, note } = (raw ?? {}) as Record<string, unknown>;
  if (typeof memberId !== "string" || !UUID.test(memberId)) return json({ error: "memberId must be a uuid" }, 400);
  if (!isDate(returnDate)) return json({ error: "returnDate must be a date (YYYY-MM-DD)" }, 400);
  const targetName = typeof returnType === "string" ? RETURNS_AS.get(returnType) : undefined;
  if (!targetName) return json({ error: "returnType must be Medical, Tenured or Normal" }, 400);
  if (note !== undefined && note !== null && typeof note !== "string") return json({ error: "note must be text" }, 400);

  const { data: statuses, error: e1 } = await db.from("patch_status").select("id, name");
  if (e1) return json({ error: "status lookup failed" }, 500);
  const { data: member, error: e2 } = await db
    .from("members").select("*").eq("id", memberId).maybeSingle();
  if (e2) return json({ error: "member lookup failed" }, 500);
  if (!member) return json({ error: "not found" }, 404);

  const current = statuses.find((s) => s.id === member.current_patch_status_id);
  if (current?.name !== "Retired") return json({ error: "not_retired" }, 409);
  if (member.retirement_type && member.retirement_type !== returnType) {
    return json({
      error: "retirement_type_mismatch",
      retirementType: member.retirement_type,
      message: `this member's retirement is recorded as ${member.retirement_type}`,
    }, 409);
  }
  const target = statuses.find((s) => s.name === targetName);
  if (!target) return json({ error: `the "${targetName}" status is missing from patch_status` }, 500);

  // Open history rows are closed on returnDate, so none may start after it.
  // Checked before anything is written, because the writes are not one transaction.
  const { data: open, error: e3 } = await db
    .from("member_patch_history").select("effective_date").eq("member_id", memberId).is("end_date", null);
  if (e3) return json({ error: "history lookup failed" }, 500);
  if ((member.retired_date && returnDate < member.retired_date)
      || open.some((h) => returnDate < h.effective_date)) {
    return json({ error: "return date is before the retirement date" }, 400);
  }

  // a. The member row, only if they are still retired.
  const changes: Record<string, unknown> = {
    current_patch_status_id: target.id,
    retired_date: null,
    came_out_of_retirement_date: returnDate,
  };
  if (targetName === "Prospect") {
    changes.prospect_date = returnDate;
    changes.full_patch_date = null;
    changes.supporter_date = null;
    changes.hangaround_date = null;
  }
  const { data: updated, error: e4 } = await db
    .from("members").update(changes)
    .eq("id", memberId).eq("current_patch_status_id", current.id)
    .select("*").maybeSingle();
  if (e4) return json({ error: "status update failed; nothing was changed" }, 500);
  if (!updated) return json({ error: "the member's status changed in the meantime; reload and check" }, 409);

  // b. Close the open history row.
  const { error: e5 } = await db
    .from("member_patch_history").update({ end_date: returnDate })
    .eq("member_id", memberId).is("end_date", null);
  if (e5) return json({ error: "the status was changed, but its history was not updated" }, 500);

  // c. Open the new one.
  const { error: e6 } = await db.from("member_patch_history").insert({
    member_id: memberId,
    patch_status_id: target.id,
    effective_date: returnDate,
    end_date: null,
    notes: note?.trim() || `Returned from retirement (${returnType})`,
  });
  if (e6) return json({ error: "the status was changed, but the new history entry was not added" }, 500);

  const { data: history, error: e7 } = await db
    .from("member_patch_history").select("*").eq("member_id", memberId)
    .order("effective_date").order("created_at");
  if (e7) return json({ error: "the change was saved, but the history could not be read back" }, 500);

  return json({ ok: true, member: updated, history });
};
