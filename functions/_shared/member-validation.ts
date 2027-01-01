// Validation shared by the Add member and member edit routes. Only the basic checks live
// here. What each route does about unknown, missing or blank fields is its own policy.

/** The text without surrounding spaces, or null if it is blank or not text. */
export function trimText(value: unknown): string | null {
  return typeof value === "string" ? value.trim() || null : null;
}

/** True only for a date the database accepts: YYYY-MM-DD and a real day, so no Feb 30 or year 0. */
export function isRealDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith("0000")) return false;
  const d = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === value;
}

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
export type GroupValues = Record<string, string | number | null>;

export const isEmpty = (values: GroupValues) => Object.values(values).every((v) => v === null);

/** Checks phone, address, emergency contact and vehicle. Returns the clean values, or what is wrong. */
export function parseGroups(input: unknown): Map<GroupName, GroupValues> | string {
  if (typeof input !== "object" || input === null || Array.isArray(input)) return "groups must be an object";
  const parsed = new Map<GroupName, GroupValues>();
  for (const [name, given] of Object.entries(input)) {
    if (!Object.hasOwn(GROUPS, name)) return `group not allowed: ${name}`;
    const group = GROUPS[name as GroupName] as Group;
    if (typeof given !== "object" || given === null || Array.isArray(given)) return `${name} must be an object`;
    for (const key of Object.keys(given)) {
      if (!Object.hasOwn(group.columns, key)) return `field not allowed: ${name}.${key}`;
    }
    const values: GroupValues = {};
    for (const [key, rule] of Object.entries(group.columns)) {
      const value = (given as Record<string, unknown>)[key];
      if (value === null) values[key] = null;
      else if (rule.year) {
        if (typeof value !== "number" || !Number.isInteger(value) || value < 1900 || value > 2100) {
          return `${group.label}: ${rule.label} must be a year from 1900 to 2100`;
        }
        values[key] = value;
      } else {
        const text = trimText(value);
        if (text === null) return `${name}.${key} must be text, or null to clear it`;
        if (rule.max && text.length > rule.max) {
          return `${group.label}: ${rule.label} is too long (${rule.max} characters at most)`;
        }
        values[key] = text;
      }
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
