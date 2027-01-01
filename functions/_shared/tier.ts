// S03 — resolveTier()
// Single source of truth for authorization. READ-ONLY: never writes.
// Runs server-side with the service role. Never import in browser code.

import type { SupabaseClient } from "@supabase/supabase-js";

export type Tier = "anon" | "locked" | "member" | "retired" | "full_patch";

export type Capability =
  | "self.read"
  | "events.read"
  | "roster.read"
  | "minutes.read"
  | "documents.download"
  | "ledger.read"
  | "vote.cast"
  | "notes.confidential.read"
  | "admin.roster"
  | "admin.officers"
  | "admin.finance"
  | "admin.documents"
  | "admin.access";

// Membership standing determines these.
const TIER_CAPS: Record<Tier, readonly Capability[]> = {
  anon: [],
  locked: [],
  member: [
    "self.read", "events.read", "roster.read", "minutes.read", "documents.download",
  ],
  retired: [
    "self.read", "events.read", "roster.read", "minutes.read", "documents.download",
  ],
  full_patch: [
    "self.read", "events.read", "roster.read", "minutes.read", "documents.download",
    "ledger.read", "vote.cast",
  ],
};

// A current, non-acting officer adds these on top of their standing.
const OFFICER_CAPS: readonly Capability[] = [
  "notes.confidential.read", "admin.documents",
];

// members.is_admin adds these, unless the member is deactivated.
const ADMIN_CAPS: readonly Capability[] = [
  "admin.roster", "admin.officers", "admin.finance", "admin.documents", "admin.access",
  "notes.confidential.read",
];

export interface Caller {
  tier: Tier;
  caps: ReadonlySet<Capability>;
  memberId: string | null;
  patchStatusId: number | null;
  rankOrder: number | null; // lower number = higher rank (patch_status.rank_order is inverted)
  isAdmin: boolean;
  isOfficer: boolean;
}

export const ANON: Caller = {
  tier: "anon", caps: new Set<Capability>(), memberId: null,
  patchStatusId: null, rankOrder: null, isAdmin: false, isOfficer: false,
};

export function can(caller: Caller, cap: Capability): boolean {
  return caller.caps.has(cap);
}

export function requireCap(caller: Caller, cap: Capability): void {
  if (!can(caller, cap)) throw new Error(`forbidden: ${cap}`);
}

interface MemberRow {
  id: string;
  is_active: boolean | null;
  is_admin: boolean | null;
  current_patch_status_id: number | null;
}

function buildCaller(
  m: MemberRow,
  statusName: string | null,
  rankOrder: number | null,
  isOfficer: boolean,
): Caller {
  let tier: Tier;

  // Retired is checked first: a retired member's is_active value is not
  // relied upon. They keep read access and lose the vote.
  if (statusName === "Retired") tier = "retired";
  else if (!m.is_active) tier = "locked";
  else if (statusName === "Full Patch") tier = "full_patch";
  else if (statusName === "Prospect" || statusName === "Hangaround") tier = "member";
  else tier = "locked"; // Supporter, Friend of, or unknown status

  const caps = new Set<Capability>(TIER_CAPS[tier]);

  if (tier === "member" || tier === "retired" || tier === "full_patch") {
    if (isOfficer) for (const c of OFFICER_CAPS) caps.add(c);
  }

  // Administrative capability is independent of patch standing, but a deactivated
  // member never holds it. Retired is exempt: is_active is not relied upon there.
  // CLAUDE.md rule 8: a locked member has no capabilities, admin flag or not.
  // Standing alone decides whether there is a session to be admin of.
  const isAdmin = m.is_admin === true && tier !== "locked";
  if (isAdmin) for (const c of ADMIN_CAPS) caps.add(c);

  return {
    tier,
    caps,
    memberId: m.id,
    patchStatusId: m.current_patch_status_id,
    rankOrder,
    isAdmin,
    isOfficer,
  };
}

/**
 * Resolve the caller from their Supabase auth user id.
 * Read-only. Returns ANON when there is no auth user or no linked member row.
 */
export async function resolveTier(
  db: SupabaseClient,
  authUserId: string | null | undefined,
): Promise<Caller> {
  if (!authUserId) return ANON;

  const { data: m, error: e1 } = await db
    .from("members")
    .select("id, is_active, is_admin, current_patch_status_id")
    .eq("auth_user_id", authUserId)
    .maybeSingle();
  if (e1) throw e1;
  if (!m) return ANON;

  let statusName: string | null = null;
  let rankOrder: number | null = null;

  if (m.current_patch_status_id != null) {
    const { data: ps, error: e2 } = await db
      .from("patch_status")
      .select("name, rank_order")
      .eq("id", m.current_patch_status_id)
      .maybeSingle();
    if (e2) throw e2;
    statusName = ps?.name ?? null;
    rankOrder = ps?.rank_order ?? null;
  }

  // Current, non-acting, already-started officer position.
  const today = new Date().toISOString().slice(0, 10);
  const { data: op, error: e3 } = await db
    .from("officer_positions")
    .select("id")
    .eq("member_id", m.id)
    .is("end_date", null)
    .eq("is_acting", false)
    .lte("start_date", today)
    .limit(1);
  if (e3) throw e3;

  return buildCaller(m, statusName, rankOrder, (op?.length ?? 0) > 0);
}
