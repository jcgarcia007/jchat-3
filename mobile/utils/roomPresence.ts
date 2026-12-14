/**
 * JChat 3.0 — room presence without identities on public channels (MOB-1). Pure: no I/O, runs in Node tests.
 *
 * Outside the venue's chat only the NUMBER of people is visible. WHO is there comes only from the server
 * (room_present_users, migration 282). The `presence:<room>` channel is just a "something changed" signal: what a device
 * publishes there carries no user id, name, username or photo, and whatever other devices publish is never read.
 */

/** What every device tracks on the presence channel. Nothing about the person. */
export const PRESENCE_SIGNAL_PAYLOAD = Object.freeze({ s: 1 });

/** A random key per connection, so Presence can tell connections apart. Not derived from the person. */
export function presenceConnectionKey(random: () => number = Math.random): string {
  const part = () => Math.floor(random() * 36 ** 8).toString(36).padStart(8, '0');
  return `c-${part()}${part()}`;
}

export interface PresentPerson {
  id: string;
  /** The name to draw; the generic fallback when the person hid their name (see `name_hidden`). */
  display_name: string;
  avatar_url: string | null;
  /** The server sent neither display name nor username (migration 291: the person turned off "show my name"). The gallery then shows only the photo. */
  name_hidden?: boolean;
  /** The table the person chose to share (migration 291), or null. Never set for people who did not turn it on. */
  table_label?: string | null;
  /** Migration 301: "@handle" beside a venue nickname, for the owner and the staff. */
  handle?: string | null;
  /** Migration 299, in a table's subchat: at this table, or just looking at its chat. */
  relation?: 'anchored' | 'visiting' | 'present';
}

const text = (value: unknown): string => (typeof value === 'string' ? value.trim() : '');

/** Rows of room_present_users → the list the chat draws. Null when the answer is not a list (keep the previous one). */
export function parsePresentRows(data: unknown, fallbackName: string): PresentPerson[] | null {
  if (!Array.isArray(data)) return null;
  const people: PresentPerson[] = [];
  const seen = new Set<string>();
  for (const row of data as Record<string, unknown>[]) {
    const id = text(row?.id);
    if (!id || seen.has(id)) continue;
    seen.add(id);
    const name = text(row.display_name) || text(row.username);
    people.push({ id, display_name: name || fallbackName, avatar_url: text(row.avatar_url) || null, name_hidden: !name, table_label: text(row.table_label) || null });
  }
  return people;
}

export const PRESENCE_SIGNAL_DEBOUNCE_MS = 1500;

/** Many channel events in a short time → one call, `delayMs` after the first of them. */
export function createSignalDebounce(
  run: () => void,
  setTimer: (fn: () => void, ms: number) => unknown,
  clearTimer: (handle: unknown) => void,
  delayMs: number = PRESENCE_SIGNAL_DEBOUNCE_MS,
): { signal: () => void; cancel: () => void } {
  let pending: unknown = null;
  return {
    signal() {
      if (pending !== null) return;
      pending = setTimer(() => {
        pending = null;
        run();
      }, delayMs);
    },
    cancel() {
      if (pending !== null) clearTimer(pending);
      pending = null;
    },
  };
}

/**
 * The owner enters without a geofence, so the server's list does not include them: put them first in their OWN row.
 * Local only (nothing is published or written), and only for the owner who is not incognito.
 */
export function withOwnerSelf(
  people: PresentPerson[],
  self: { id: string | null | undefined; display_name: string; avatar_url: string | null },
  options: { isOwner: boolean; incognito: boolean },
): PresentPerson[] {
  const { id, display_name, avatar_url } = self;
  if (!options.isOwner || options.incognito || !id || people.some((person) => person.id === id)) return people;
  return [{ id, display_name, avatar_url }, ...people];
}

/** The error of a call to a database function that is not on the server yet (the app can ship before a migration is applied). */
export function isMissingFunctionError(error: unknown): boolean {
  if (!error || typeof error !== 'object') return false;
  const { code, message } = error as { code?: unknown; message?: unknown };
  const detail = `${typeof code === 'string' ? code : ''} ${typeof message === 'string' ? message : ''}`;
  return /could not find the function|does not exist|PGRST202|42883/i.test(detail);
}
