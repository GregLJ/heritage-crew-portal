import type { SupabaseClient } from "@supabase/supabase-js";
import { GROUPS, isEmpty, type GroupName, type GroupValues } from "./member-validation.ts";

// Member details kept in their own tables. The admin edit form shows one row of each:
// the primary one, or the oldest if none is marked primary.
// Only the columns listed in GROUPS are read or written.
// Notes are separate: they are append-only, so there is only readContact and addNote.
type Row = { id: string } & Record<string, unknown>;
export type Note = { id: string; note_text: string; created_at: string | null };
export type Contact = { groups: Record<GroupName, Row | null>; notes: Note[] };

/** Returns null if any of the tables can't be read. Confidential notes are never included. */
export async function readContact(db: SupabaseClient, memberId: string): Promise<Contact | null> {
  const columns = (name: GroupName) => ["id", ...Object.keys(GROUPS[name].columns)].join(", ");
  const primary = (name: GroupName) => db.from(GROUPS[name].table).select(columns(name))
    .eq("member_id", memberId)
    .order("is_primary", { ascending: false, nullsFirst: false }).order("created_at").order("id").limit(1);
  const [phone, address, emergency, vehicle, notes] = await Promise.all([
    primary("phone"), primary("address"), primary("emergency"), primary("vehicle"),
    // Only notes marked not confidential: an unmarked one is treated as confidential.
    db.from("member_notes").select("id, note_text, created_at")
      .eq("member_id", memberId).eq("is_confidential", false)
      .order("created_at", { ascending: false, nullsFirst: false }).order("id"),
  ]);
  if (phone.error || address.error || emergency.error || vehicle.error || notes.error) return null;
  const rows = (data: unknown) => (data ?? []) as Row[];
  return {
    groups: {
      phone: rows(phone.data)[0] ?? null,
      address: rows(address.data)[0] ?? null,
      emergency: rows(emergency.data)[0] ?? null,
      vehicle: rows(vehicle.data)[0] ?? null,
    },
    notes: notes.data as Note[],
  };
}

/** Adds one ordinary (not confidential) note. Existing notes are never updated or deleted. */
export async function addNote(db: SupabaseClient, memberId: string, text: string, createdBy: string | null) {
  return db.from("member_notes")
    .insert({ member_id: memberId, note_text: text, is_confidential: false, created_by: createdBy })
    .select("id, note_text, created_at").single();
}

/** Updates, adds or (when every value is empty) removes one row. Returns the database error, if any. */
export async function saveGroup(
  db: SupabaseClient, memberId: string, name: GroupName, values: GroupValues,
  rowId: string | null,
): Promise<{ code?: string } | null> {
  const { table } = GROUPS[name];
  if (isEmpty(values)) {
    if (!rowId) return null;
    return (await db.from(table).delete().eq("id", rowId).eq("member_id", memberId)).error;
  }
  if (rowId) {
    const { data, error } = await db.from(table).update(values)
      .eq("id", rowId).eq("member_id", memberId).select("id");
    return error ?? (data.length ? null : {}); // no row: someone else just removed it
  }
  return (await db.from(table).insert({ ...values, is_primary: true, member_id: memberId })).error;
}
