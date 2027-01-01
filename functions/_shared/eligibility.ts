// Minimum days at each status before the next one. Retired is the top, so it has none.
// The advance route enforces these and the roster displays them.
// The database has its own copy of the same numbers, in v_member_eligibility,
// check_patch_eligibility and check_retirement_eligibility. Change them together.
const DAYS_BEFORE_NEXT = new Map([
  ["Friend of", 0],
  ["Supporter", 30],
  ["Hangaround", 30],
  ["Prospect", 300],
  ["Full Patch", 3650],
]);

// The first day (YYYY-MM-DD) a member may move up, given the date they reached
// their current status. Null if that date is unknown or there is no next status.
export function eligibleOn(status: string | null, since: string | null): string | null {
  const days = status === null ? undefined : DAYS_BEFORE_NEXT.get(status);
  if (days === undefined || !since) return null;
  const d = new Date(`${since}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}
