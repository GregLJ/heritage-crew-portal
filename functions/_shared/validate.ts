// Field rules shared by the Add member and member edit routes.

/** The text without surrounding spaces, or null if it is blank or not text. */
export function cleanText(value: unknown): string | null {
  return typeof value === "string" ? value.trim() || null : null;
}

/** True only for a real calendar day written YYYY-MM-DD: 2027-02-30 is refused. */
export function isDate(value: string): boolean {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const d = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === value;
}
