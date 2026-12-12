/**
 * JChat 3.0 — saving a menu item must not fail as a whole because of an OPTIONAL column.
 *
 * Why: the owner's UPDATE on public.menu_items is a per-column allow-list and Postgres rejects the WHOLE statement (403 / 42501) when one
 * column has no grant (2026-12-11: name_alt, description_alt and the staff notes had none, so no product could be edited).
 * Migration 292 grants them; this is the second line of defence: if the server ever refuses only these bilingual columns, the
 * editor retries WITHOUT them and warns, so name, price, photo and the rest still save.
 * Staff notes do not travel in menu_items at all (migration 294): they live in menu_item_staff_notes, readable only by the venue. Pure on purpose: tested in scripts/menu-save.test.mjs.
 */

/** Columns the editor sends that are not part of the core product (each has its own grant, added after the original allow-list of 095). */
export const OPTIONAL_ITEM_COLUMNS = ['name_alt', 'description_alt'] as const;

/** True for «permission denied» (SQLSTATE 42501 / HTTP 401-403) as PostgREST reports it, whether a plain object or an Error. */
export function isPermissionDenied(e: unknown): boolean {
  if (typeof e !== 'object' || e === null) return false;
  const r = e as Record<string, unknown>;
  const code = String(r.code ?? r.status ?? '');
  return code === '42501' || code === '401' || code === '403' || /permission denied/i.test(String(r.message ?? ''));
}

/** Copy of the payload without the optional columns. */
export function withoutOptionalColumns<T extends Record<string, unknown>>(payload: T): Omit<T, (typeof OPTIONAL_ITEM_COLUMNS)[number]> {
  const copy: Record<string, unknown> = { ...payload };
  for (const col of OPTIONAL_ITEM_COLUMNS) delete copy[col];
  return copy as Omit<T, (typeof OPTIONAL_ITEM_COLUMNS)[number]>;
}

/** Row of menu_item_staff_notes for what the editor holds; null when both are empty (the row is deleted). */
export function staffNoteRow(menuItemId: string, businessId: string, note: string, alt: string) {
  const staff_details = note.trim() || null;
  const staff_details_alt = alt.trim() || null;
  return staff_details || staff_details_alt ? { menu_item_id: menuItemId, business_id: businessId, staff_details, staff_details_alt } : null;
}

type StaffNotes = { staff_details: string | null; staff_details_alt: string | null };

/** Items with their notes from menu_item_staff_notes. Without a row the item keeps what it had (the old columns, before 294). */
export function withStaffNotes<T extends { id: string } & StaffNotes>(items: T[], notes: ({ menu_item_id: string } & StaffNotes)[]): T[] {
  const byId = new Map(notes.map((n) => [n.menu_item_id, n]));
  return items.map((item) => {
    const n = byId.get(item.id);
    return n ? { ...item, staff_details: n.staff_details, staff_details_alt: n.staff_details_alt } : item;
  });
}
