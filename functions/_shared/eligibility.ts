// Seniority is this order and nothing else. patch_status.rank_order is for display.
// public/index.html has a copy for its dropdown; the server decides.
export const LADDER = ["Friend of", "Supporter", "Hangaround", "Prospect", "Full Patch", "Retired"];

// Minimum days at each status before the next one. Retired is the top, so it has none.
// The advance route enforces these; the roster and the eligibility report display them.
// The database has its own copy of the same numbers, in v_member_eligibility,
// check_patch_eligibility and check_retirement_eligibility. Change them together.
const DAYS_BEFORE_NEXT = new Map([
  ["Friend of", 0],
  ["Supporter", 30],
  ["Hangaround", 30],
  ["Prospect", 300],
  ["Full Patch", 3650],
]);

// The date a member reached each status. Friends of the club have no status date.
const STATUS_DATE = {
  "Friend of": "date_joined",
  "Supporter": "supporter_date",
  "Hangaround": "hangaround_date",
  "Prospect": "prospect_date",
  "Full Patch": "full_patch_date",
  "Retired": "retired_date",
} as const;
type StatusDates = Record<typeof STATUS_DATE[keyof typeof STATUS_DATE], string | null>;

// The next status up, or null for Retired and anything not on the ladder.
export function nextStatus(status: string | null): string | null {
  const rung = status === null ? -1 : LADDER.indexOf(status);
  return rung < 0 ? null : LADDER[rung + 1] ?? null;
}

// The date a member reached their current status, or null if it isn't recorded.
export function statusDate(status: string | null, dates: StatusDates): string | null {
  const column = STATUS_DATE[status as keyof typeof STATUS_DATE];
  return column ? dates[column] : null;
}

// The first day (YYYY-MM-DD) a member may move up, given the date they reached
// their current status. Null if that date is unknown or there is no next status.
export function eligibleOn(status: string | null, since: string | null): string | null {
  const days = status === null ? undefined : DAYS_BEFORE_NEXT.get(status);
  if (days === undefined || !since) return null;
  const d = new Date(`${since}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}
