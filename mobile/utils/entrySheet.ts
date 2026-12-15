/**
 * JChat 3.0 — when the entry sheet of a venue's chat is shown (pure: no React, runs in Node tests).
 *
 * The rule: the sheet comes up every time the venue is entered from OUTSIDE the chat (nearby list, map, QR / link,
 * reservation card), even with the venue session still open; never on the way back to it (the "Volver al chat" bar,
 * back from a screen opened from the chat, a notification of that chat, the background).
 *
 * The intent travels in the route, it is not guessed: an outside entry sends a fresh `entryNonce`, a return does not.
 * The chat screen removes the param as soon as it reads it, so it counts once.
 */

/**
 * 'first'  — no session of this venue yet: the person is not inside until they press Enter.
 * 'again'  — session open, the chat mounted by an outside entry: the sheet is on top, Cancel goes back where they were.
 * 'over'   — the chat was already mounted: the sheet is on top, Cancel returns to that chat.
 * 'closed' — the chat.
 */
export type EntrySheet = 'first' | 'again' | 'over' | 'closed';

let sequence = 0;

export function newEntryNonce(): string {
  sequence += 1;
  return `${Date.now().toString(36)}-${sequence}`;
}

export function sheetOnMount(input: { sessionRoomId: string | null | undefined; roomId: string; entryNonce: string | undefined }): EntrySheet {
  if (input.sessionRoomId !== input.roomId) return 'first';
  return input.entryNonce ? 'again' : 'closed';
}

/** A nonce that arrives with the chat already mounted (popTo / navigate to the open room). */
export function sheetOnNonce(current: EntrySheet, entryNonce: string | undefined): EntrySheet {
  return entryNonce && current === 'closed' ? 'over' : current;
}

export function cancelClosesSheetOnly(sheet: EntrySheet): boolean {
  return sheet === 'over';
}
