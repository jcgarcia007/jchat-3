/**
 * JChat 3.0 — saving a menu item must not fail as a whole because of an OPTIONAL column.
 *
 * Why: the owner's UPDATE on public.menu_items is a per-column allow-list and Postgres rejects the WHOLE statement (403 / 42501) when one
 * column has no grant (2026-12-11: name_alt, description_alt, staff_details, staff_details_alt had none, so no product could be edited).
 * Migration 292 grants them; this is the second line of defence: if the server ever refuses only these bilingual / staff-note columns, the
 * editor retries WITHOUT them and warns, so name, price, photo and the rest still save. Pure on purpose: tested in scripts/menu-save.test.mjs.
 */

/** Columns the editor sends that are not part of the core product (each has its own grant, added after the original allow-list of 095). */
export const OPTIONAL_ITEM_COLUMNS = ['name_alt', 'description_alt', 'staff_details', 'staff_details_alt'] as const;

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
