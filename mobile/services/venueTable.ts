/**
 * JChat 3.0 — the table QR token of the current venue entry, kept IN MEMORY only.
 *
 * resolve_venue_entry returns `table_qr_token` when the person came in through a table QR. The framed menu on the web
 * (menu sheet) needs it to put the order on that table, so the chat's menu sheet hands it over by postMessage.
 * It is deliberately not a navigation param and not persisted: route params can be written to the browser URL and
 * history, and storage survives the visit. A new entry (with or without a table) replaces it; leaving the venue
 * clears it. Never log it.
 */

let current: { roomId: string; token: string } | null = null;

/** Called by the entry flow with the room it opens and the table token (null when the entry had no table). */
export function setEntryTableToken(roomId: string, token: string | null | undefined): void {
  current = token ? { roomId, token } : null;
}

/** The token for this room's entry, or null (no table / another room). */
export function getEntryTableToken(roomId: string | null | undefined): string | null {
  return current && roomId && current.roomId === roomId ? current.token : null;
}

export function clearEntryTableToken(): void {
  current = null;
}

/**
 * The table of a link / QR that has NOT been confirmed yet (E6). Opening the link writes nothing: the table is claimed only when
 * the person presses Enter on the entry sheet. It is tied to that entry's nonce, so no later entry can pick it up.
 */
export interface ProposedTable {
  nonce: string;
  roomId: string;
  token: string | null;
}

let proposed: ProposedTable | null = null;

/** Called by the entry flow for every link it opens (token null when the link had no table). */
export function proposeEntryTable(nonce: string, roomId: string, token: string | null | undefined): void {
  proposed = { nonce, roomId, token: token ?? null };
}

/** The table that came with this entry, or null (another way in). The sheet keeps it until Enter or Cancel. */
export function proposedTableFor(nonce: string | undefined, roomId: string): ProposedTable | null {
  return proposed && nonce && proposed.nonce === nonce && proposed.roomId === roomId ? proposed : null;
}

/** Enter was pressed: the menu gets the table, and it is claimed unless the person is the owner or staff. */
export function confirmEntryTable(table: ProposedTable | null, options: { staff: boolean; claim: (token: string | null) => void }): void {
  if (!table) return;
  setEntryTableToken(table.roomId, table.token);
  if (!options.staff) options.claim(table.token);
}
