/**
 * JChat 3.0 — "Show my table" (migration 298): the pure rules of the app (no I/O, runs in Node tests).
 * The SERVER decides who sees a table. Here: reading its answer, what the switch shows, what is saved and when the one-time
 * sheet is needed. A null state means the server does not have migration 298: the app behaves as before.
 */

export interface TableVisibility {
  /** What others see now. */
  visible: boolean;
  /** What the person chose, if they did. */
  choice: 'on' | 'off' | null;
  /** They have seen the notice (the sheet with the switch) at least once. */
  disclosed: boolean;
}

export function parseTableVisibility(data: unknown): TableVisibility | null {
  if (!data || typeof data !== 'object') return null;
  const row = data as Record<string, unknown>;
  if (typeof row.visible !== 'boolean' || typeof row.disclosed !== 'boolean') return null;
  return { visible: row.visible, disclosed: row.disclosed, choice: row.choice === 'on' || row.choice === 'off' ? row.choice : null };
}

/** The switch of the entry sheet (and of the one-time sheet): on unless the person chose off. */
export function sheetTableOn(state: TableVisibility): boolean {
  return state.choice !== 'off';
}

/** What "enter" / "done" saves. `touched` = what the person set on the switch, null if they left it alone. */
export function disclosurePatch(touched: boolean | null): { tableDisclosureSeenAt: true; tableVisibility?: 'on' | 'off' } {
  return touched === null
    ? { tableDisclosureSeenAt: true }
    : { tableDisclosureSeenAt: true, tableVisibility: touched ? 'on' : 'off' };
}

/** The small sheet, once: a table scanned while already inside, by someone who never saw the notice. `staff` null = not known yet. */
export function needsTableNotice(input: {
  tableLabel: string | null | undefined;
  entered: boolean;
  state: TableVisibility | null;
  staff: boolean | null;
}): boolean {
  const { tableLabel, entered, state, staff } = input;
  return !!tableLabel && entered && !!state && !state.disclosed && state.choice === null && staff === false;
}

/** They switched it off while others can see it: that must be saved before going on (a failed save would leave it shown). */
export function hidesTableNow(touched: boolean | null, state: TableVisibility | null): boolean {
  return touched === false && !!state && state.visible;
}

/** A refresh that fails keeps what the server last said (dropping it would bring back an older copy of the old key). */
export function keepTableState(previous: TableVisibility | null, fetched: TableVisibility | null): TableVisibility | null {
  return fetched ?? previous;
}

/**
 * Privacy saves the whole privacy_settings object, and the server reads a change of its old table key as a choice (298):
 * the key always carries what the server says now, so an older copy on screen can never turn the table back on.
 */
export function withTableState<T extends { showTableInVenueGallery?: boolean }>(privacy: T, state: TableVisibility | null): T {
  return state ? { ...privacy, showTableInVenueGallery: state.visible } : privacy;
}
