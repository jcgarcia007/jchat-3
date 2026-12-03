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
  display_name: string;
  avatar_url: string | null;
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
    people.push({ id, display_name: text(row.display_name) || text(row.username) || fallbackName, avatar_url: text(row.avatar_url) || null });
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
