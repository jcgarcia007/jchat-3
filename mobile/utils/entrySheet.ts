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

/** Largest system text size at which the fine print stays pinned above Enter (iOS "xxxLarge" is 1.35, Android "largest" 1.3). */
export const FINE_PRINT_MAX_PINNED_SCALE = 1.4;
/** Below this height per text-size unit a pinned block would eat the sheet. */
export const FINE_PRINT_MIN_HEIGHT_PER_SCALE = 500;

/**
 * Whether the terms, the why of the location and the 24 h note are fixed above Enter (always visible) or go first inside the
 * scrolling part (very large text or a very short screen, where a fixed block would leave no room for the rest).
 */
export function finePrintPinned(fontScale: number, windowHeight: number): boolean {
  const scale = fontScale > 0 ? fontScale : 1;
  return scale <= FINE_PRINT_MAX_PINNED_SCALE && windowHeight / scale >= FINE_PRINT_MIN_HEIGHT_PER_SCALE;
}

/**
 * Space between the blocks of the sheet. On a short screen (a 320 × 640 Android) 16 pt left the games card cut behind the fixed
 * lines in Spanish.
 */
export function sheetGap(windowHeight: number): number {
  return windowHeight < 700 ? 12 : 16;
}
