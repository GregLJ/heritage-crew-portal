# Heritage Crew Portal — Project Rules

## Non-negotiables

1. **Never write `current_patch_status_id`, `patch_status_id`, or any `officer_positions` row from automated code.**
   No trigger, cron, webhook, edge function, or scheduled job. Advancements, removals,
   suspensions, and officer changes are voted on by members and executed manually by an
   officer or admin. Code may read, compute, and recommend. Code never executes.
2. **No financial trigger changes a member's standing.** Non-payment never auto-suspends,
   auto-removes, or auto-restricts a member.
3. **The financial ledger is append-only.** No UPDATE, no DELETE. Corrections are new
   reversing entries with a reference to the original.
4. **PII is self-only by default.** A member reads their own record; officers read what
   their role requires. Confidential notes (`member_notes.is_confidential`) require an
   explicit capability check.
5. **No `service_role` key in browser code.** All privileged database access is server-side.
   The client never calls tables directly — RLS is deny-all on all 22 tables by design.
6. **Every authorization decision goes through `resolveTier()`** and nothing else.
7. **No hardcoded chapter, member, or officer names in application code.** The chapter is
   data, not a constant — this repo is the template for future charters.
8. **A locked member has no capabilities**, whatever `is_admin` says.

## Database facts (verified 2027-01-01)

- 22 tables in `public`, RLS enabled on all, zero policies. All access is via the service role.
- `patch_status.rank_order` is **inverted**: lower number = higher rank.
  Full Patch 1, Retired 2 (is_active=false on the status row), Prospect 3,
  Hangaround 4, Supporter 5, Friend of 6.
- Access floor: **Hangaround and above**. Supporter and Friend of have no login.
- Retired members retain portal access (events, own record, attend free) but no vote.
- Officer positions: President, VP, Sergeant at Arms, Treasurer cannot be acting;
  Road Captain, Prayer Sergeant, Secretary can be (acting_min_patch_rank 3).
- `v_current_officers` does NOT filter `is_acting` or future `start_date` — do not use it
  as the officer-access check.
- `onboarding_new_member`, `sync_attendance_from_sheet`, `sync_event_from_calendar` are
  SECURITY DEFINER and already deny EXECUTE to anon and authenticated. Only the service role calls them.
- `meeting_minutes.is_approved` is the draft-vs-approved gate.
- Dues live in `dues_periods` (amount per period) and `dues_payments`. `members` holds only
  `dues_exempt` / `dues_exemption_reason`.
- Attendance thresholds: Hangaround 30d, Prospect 30d, Full Patch 300d,
  Disciple Bar 365d, DFFD 730d, Retirement 3650d. These live in the views.
- Storage: no buckets exist yet.

## Working rules

- Migrations are additive, live in `charter-kit/migrations/NNNN_name.sql`, and open with
  `begin;` and close with `commit;`. Every migration is followed by a verification query.
- Never run `pg_dump` or any destructive statement without being asked.
- Section IDs (S00, S01, ...) are tracked in `docs/SECTIONS.md`.
- Read the schema before naming a column. If a column's existence is unverified, say so.
