import type { SupabaseClient } from "@supabase/supabase-js";

// Member details kept in their own tables. The admin edit form shows one row of each:
// the primary one, or the oldest if none is marked primary.
// Only the columns listed here are read or written.
// Notes are separate: they are append-only, so there is only readContact and addNote.
type Rule = { label: string; max?: number; required?: true; year?: true };
type Group = { table: string; label: string; columns: Record<string, Rule> };

export const GROUPS = {
  phone: {
    table: "member_phone_numbers", label: "phone",
    columns: { phone_number: { label: "phone number", max: 30, required: true } },
  },
  address: {
    table: "member_addresses", label: "address",
    columns: {
      street_1: { label: "street", max: 255, required: true },
      street_2: { label: "street line 2", max: 255 },
      city: { label: "city", max: 100, required: true },
      state: { label: "state", max: 50, required: true },
      postal_code: { label: "ZIP", max: 20 },
    },
  },
  emergency: {
    table: "member_emergency_contacts", label: "emergency contact",
    columns: {
      contact_name: { label: "name", max: 150, required: true },
      phone_number: { label: "phone", max: 30, required: true },
      relationship: { label: "relationship", max: 100 },
    },
  },
  vehicle: {
    table: "member_vehicles", label: "vehicle",
    columns: {
      year: { label: "year", year: true },
      make: { label: "make", max: 50 },
      model: { label: "model", max: 50 },
      plate_number: { label: "plate", max: 20 },
    },
  },
} satisfies Record<string, Group>;

export type GroupName = keyof typeof GROUPS;
type Row = { id: string } & Record<string, unknown>;
type Values = Record<string, string | number | null>;
export type Note = { id: string; note_text: string; created_at: string | null };
export type Contact = { groups: Record<GroupName, Row | null>; notes: Note[] };

const groupOf = (name: GroupName): Group => GROUPS[name];
const isEmpty = (values: Values) => Object.values(values).every((v) => v === null);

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

/** Checks the "groups" part of an update. Returns the clean values, or what is wrong. */
export function parseGroups(input: unknown): Map<GroupName, Values> | string {
  if (typeof input !== "object" || input === null || Array.isArray(input)) return "groups must be an object";
  const parsed = new Map<GroupName, Values>();
  for (const [name, given] of Object.entries(input)) {
    if (!Object.hasOwn(GROUPS, name)) return `group not allowed: ${name}`;
    const group = groupOf(name as GroupName);
    if (typeof given !== "object" || given === null || Array.isArray(given)) return `${name} must be an object`;
    for (const key of Object.keys(given)) {
      if (!Object.hasOwn(group.columns, key)) return `field not allowed: ${name}.${key}`;
    }
    const values: Values = {};
    for (const [key, rule] of Object.entries(group.columns)) {
      const value = (given as Record<string, unknown>)[key];
      if (value === null) values[key] = null;
      else if (rule.year) {
        if (typeof value !== "number" || !Number.isInteger(value) || value < 1900 || value > 2100) {
          return `${group.label}: ${rule.label} must be a year from 1900 to 2100`;
        }
        values[key] = value;
      } else if (typeof value !== "string" || value.trim() === "") {
        return `${name}.${key} must be text, or null to clear it`;
      } else if (rule.max && value.trim().length > rule.max) {
        return `${group.label}: ${rule.label} is too long (${rule.max} characters at most)`;
      } else values[key] = value.trim();
    }
    if (!isEmpty(values)) {
      const missing = Object.entries(group.columns)
        .filter(([key, rule]) => rule.required && values[key] === null).map(([, rule]) => rule.label);
      if (missing.length) return `${group.label} also needs: ${missing.join(", ")}`;
    }
    parsed.set(name as GroupName, values);
  }
  return parsed;
}

/** Updates, adds or (when every value is empty) removes one row. Returns the database error, if any. */
export async function saveGroup(
  db: SupabaseClient, memberId: string, name: GroupName, values: Values,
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
