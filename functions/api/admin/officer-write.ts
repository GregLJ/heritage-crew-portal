import { json } from "../../_shared/http.ts";
import { serviceDb, callerUserId, type Env } from "../../_shared/db.ts";
import { resolveTier, can } from "../../_shared/tier.ts";
import { isRealDate, trimText } from "../../_shared/member-validation.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// POST /api/admin/officer-write — records a decision the members already made.
// Only ever called by an admin pressing the button (CLAUDE.md rule 1).
//   { action: "appoint", memberId, positionTypeId, startDate, isActing?, actingReason?, notes?,
//     voteOverrideApproved?, voteOverrideReason? }
//   { action: "end", memberId, positionId, endDate }
// A rule that only a vote can set aside answers 400 with overrideAllowed: true.
export const onRequestPost: PagesFunction<Env> = async ({ request, env }) => {
  const db = serviceDb(env);
  const caller = await resolveTier(db, await callerUserId(request, db));
  if (!can(caller, "admin.roster")) return json({ error: "forbidden" }, 403);

  let raw: unknown;
  try { raw = await request.json(); } catch { return json({ error: "invalid JSON" }, 400); }
  const body = (raw ?? {}) as Record<string, unknown>;
  const { action, memberId } = body;
  if (typeof memberId !== "string" || !UUID.test(memberId)) return json({ error: "memberId must be a uuid" }, 400);
  // The server's own UTC date, as in status-advance.
  const today = new Date().toISOString().slice(0, 10);

  if (action === "end") {
    const { positionId, endDate } = body;
    if (typeof positionId !== "string" || !UUID.test(positionId)) return json({ error: "positionId must be a uuid" }, 400);
    if (typeof endDate !== "string" || !isRealDate(endDate)) {
      return json({ error: "endDate must be a date (YYYY-MM-DD)" }, 400);
    }
    if (endDate > today) return json({ error: `End date cannot be in the future (today is ${today})` }, 400);

    const { data: row, error: e1 } = await db.from("officer_positions")
      .select("start_date, end_date").eq("id", positionId).eq("member_id", memberId).maybeSingle();
    if (e1) return json({ error: "officer lookup failed" }, 500);
    if (!row) return json({ error: "not found" }, 404);
    if (row.end_date !== null) return json({ error: "that position has already ended" }, 409);
    if (endDate < row.start_date) {
      return json({ error: `End date cannot be before the start date (${row.start_date})` }, 400);
    }

    const { data: ended, error: e2 } = await db.from("officer_positions").update({ end_date: endDate })
      .eq("id", positionId).eq("member_id", memberId).is("end_date", null)
      .select("*").maybeSingle();
    if (e2) return json({ error: "the position could not be ended" }, 500);
    if (!ended) return json({ error: "that position has already ended" }, 409);
    return json({ ok: true, position: ended });
  }
  if (action !== "appoint") return json({ error: "unknown action" }, 400);

  const { positionTypeId, startDate } = body;
  if (typeof positionTypeId !== "number" || !Number.isInteger(positionTypeId)) {
    return json({ error: "positionTypeId must be a whole number" }, 400);
  }
  if (typeof startDate !== "string" || !isRealDate(startDate)) {
    return json({ error: "startDate must be a date (YYYY-MM-DD)" }, 400);
  }
  for (const key of ["isActing", "voteOverrideApproved"]) {
    if (body[key] !== undefined && typeof body[key] !== "boolean") return json({ error: `${key} must be true or false` }, 400);
  }
  for (const key of ["actingReason", "voteOverrideReason", "notes"]) {
    const value = body[key] ?? null;
    if (value !== null && typeof value !== "string") return json({ error: `${key} must be text` }, 400);
  }
  const isActing = body.isActing === true;
  const actingReason = trimText(body.actingReason);
  const overrideReason = trimText(body.voteOverrideReason);

  const { data: member, error: e1 } = await db.from("members")
    .select("date_joined, current_patch_status_id").eq("id", memberId).maybeSingle();
  if (e1) return json({ error: "member lookup failed" }, 500);
  if (!member) return json({ error: "not found" }, 404);
  const { data: type, error: e2 } = await db.from("officer_position_types")
    .select("title, can_be_acting, acting_min_patch_rank").eq("id", positionTypeId).maybeSingle();
  if (e2) return json({ error: "position lookup failed" }, 500);
  if (!type) return json({ error: "unknown position" }, 400);

  if (member.date_joined && startDate < member.date_joined) {
    return json({ error: `Start date cannot be before the member joined (${member.date_joined})` }, 400);
  }

  // One open row per position, acting or not. Returns the refusal, or null when it is free.
  const taken = async () => {
    const { data: open, error } = await db.from("officer_positions")
      .select("member_id").eq("position_type_id", positionTypeId).is("end_date", null).limit(1);
    if (error) return json({ error: "officer lookup failed" }, 500);
    if (open.length === 0) return null;
    const { data: holder } = await db.from("members")
      .select("first_name, last_name").eq("id", open[0].member_id).maybeSingle();
    const name = holder ? `${holder.first_name} ${holder.last_name}` : "another member";
    return json({ error: `${type.title} is already held by ${name}; end that term first` }, 409);
  };
  const refusal = await taken();
  if (refusal) return refusal;

  if (isActing && !actingReason) return json({ error: "an acting appointment needs a reason" }, 400);

  // The rules a vote override can set aside. Official: Full Patch only, so not Retired,
  // which ranks above Prospect. Acting: what the position type allows.
  const { data: statuses, error: e4 } = await db.from("patch_status").select("id, name, rank_order");
  if (e4) return json({ error: "status lookup failed" }, 500);
  const status = statuses.find((s) => s.id === member.current_patch_status_id);
  const thisMember = `this member is ${status?.name ?? "of unknown status"}`;
  let broken: string | null = null;
  if (!isActing) {
    if (status?.name !== "Full Patch") broken = `${type.title} needs Full Patch; ${thisMember}`;
  } else {
    if (type.can_be_acting !== true) broken = `${type.title} cannot be held as acting`;
    else if (type.acting_min_patch_rank !== null) {
      // A lower rank_order is more senior.
      if (!status || status.rank_order === null || status.rank_order > type.acting_min_patch_rank) {
        const minimum = statuses.find((s) => s.rank_order === type.acting_min_patch_rank)?.name;
        broken = `acting ${type.title} needs ${minimum ?? `rank ${type.acting_min_patch_rank}`} or higher; ${thisMember}`;
      }
    }
  }
  if (broken && body.voteOverrideApproved !== true) return json({ error: broken, overrideAllowed: true }, 400);
  if (broken && !overrideReason) return json({ error: "a vote override needs a reason", overrideAllowed: true }, 400);
  if (!broken && body.voteOverrideApproved === true) {
    return json({ error: "this appointment does not need a vote override" }, 400);
  }

  const { data: position, error: e3 } = await db.from("officer_positions").insert({
    member_id: memberId,
    position_type_id: positionTypeId,
    start_date: startDate,
    is_acting: isActing,
    acting_reason: isActing ? actingReason : null,
    vote_override_approved: broken !== null,
    vote_override_reason: broken ? overrideReason : null,
    vote_override_date: broken ? today : null,
    vote_override_recorded_by: broken ? caller.memberId : null,
    notes: trimText(body.notes),
  }).select("*").single();
  if (e3) {
    // P0001 is the table's own trigger: someone else filled the position a moment ago.
    const late = e3.code === "P0001" ? await taken() : null;
    return late ?? json({ error: "the appointment could not be recorded" }, 500);
  }
  return json({ ok: true, position });
};
