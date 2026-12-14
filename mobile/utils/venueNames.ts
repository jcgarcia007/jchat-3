/**
 * JChat 3.0 — the name each person chose for a venue (migration 301). Pure: no React, no Supabase.
 * The server decides what may be seen; here only how the app reads it.
 */

export type VenueNameMode = 'name' | 'username' | 'nickname';

/** Mine at one venue (my_venue_identity). `displayName` null + `legacyHidden` = only my photo, until I choose. */
export interface VenueIdentity {
  mode: VenueNameMode;
  nickname: string | null;
  displayName: string | null;
  username: string | null;
  chosen: boolean;
  legacyHidden: boolean;
  /** Somebody present already had my nickname when I came in: I am seen by my name until I pick another. */
  clash: boolean;
  minutesLeft: number;
}

export const NICKNAME_MAX = 20;

const MODES: readonly string[] = ['name', 'username', 'nickname'];
const str = (value: unknown): string | null => (typeof value === 'string' && value.trim() ? value : null);

export function parseVenueIdentity(data: unknown): VenueIdentity | null {
  if (!data || typeof data !== 'object' || Array.isArray(data)) return null;
  const row = data as Record<string, unknown>;
  if (typeof row.mode !== 'string' || !MODES.includes(row.mode)) return null;
  return {
    mode: row.mode as VenueNameMode,
    nickname: str(row.nickname),
    displayName: str(row.display_name),
    username: str(row.username),
    chosen: row.chosen === true,
    legacyHidden: row.legacy_hidden === true,
    clash: row.clash === true,
    minutesLeft: typeof row.minutes_left === 'number' ? row.minutes_left : 0,
  };
}

export function initialMode(identity: VenueIdentity): VenueNameMode {
  if (identity.chosen) return identity.mode;
  return identity.legacyHidden ? 'nickname' : 'name';
}

/** What the row of the entry sheet says; null = "only your photo". */
export function rowName(identity: VenueIdentity): string | null {
  if (identity.legacyHidden && !identity.chosen) return null;
  return identity.displayName ?? (identity.username ? `@${identity.username}` : null);
}

export type IdentityError = { kind: 'taken' | 'not_allowed' | 'empty' | 'unknown' } | { kind: 'too_soon'; minutes: number };

export function identityError(error: unknown): IdentityError {
  const e = (error ?? {}) as { message?: unknown; details?: unknown };
  const message = typeof e.message === 'string' ? e.message : '';
  if (message.includes('nickname_taken')) return { kind: 'taken' };
  if (message.includes('nickname_not_allowed')) return { kind: 'not_allowed' };
  if (message.includes('nickname_empty')) return { kind: 'empty' };
  if (message.includes('nickname_too_soon')) {
    const minutes = Number(e.details);
    return { kind: 'too_soon', minutes: Number.isInteger(minutes) && minutes > 0 ? minutes : 10 };
  }
  return { kind: 'unknown' };
}

/** Code points, as the server counts them (an emoji is one). */
export const nicknameLength = (value: string): number => [...value].length;

export const limitNickname = (value: string): string => [...value.replace(/[\r\n\u2028\u2029]/g, '')].slice(0, NICKNAME_MAX).join('');

/** "@handle" beside a nickname. The server only sends the username of a nickname to the owner, the staff and yourself. */
export function handleFor(row: { mode: string | null | undefined; username: string | null | undefined }): string | null {
  return row.mode === 'nickname' && row.username ? `@${row.username}` : null;
}

/** The "@handle" line under a name, unless the name already is the handle or there is none to show. */
export function secondLine(name: string | null | undefined, username: string | null | undefined): string | null {
  if (!name?.trim() || !username || name === `@${username}`) return null;
  return `@${username}`;
}

export interface VenueNameRow {
  id: string;
  display_name: string | null;
  username: string | null;
  mode: string | null;
}

export interface PublicRow {
  id: string;
  display_name: string | null;
  username: string | null;
  avatar_url: string | null;
}

/**
 * Photos come from the public profile, names from the venue. `venue` null = a server without migration 301: names as before.
 * Somebody the venue does not return gets NO name (never the real one: they may be using a nickname).
 */
export function mergeProfiles(ids: readonly string[], profiles: readonly PublicRow[], venue: readonly VenueNameRow[] | null): { id: string; name: string | null; avatar: string | null; handle: string | null }[] {
  const byId = new Map(profiles.map((p) => [p.id, p]));
  const named = new Map((venue ?? []).map((v) => [v.id, v]));
  return ids.map((id) => {
    const profile = byId.get(id);
    const row = venue === null ? null : named.get(id);
    const name = venue === null
      ? profile?.display_name ?? profile?.username ?? null
      : str(row?.display_name) ?? (row?.username ? `@${row.username}` : null);
    return { id, name, avatar: profile?.avatar_url ?? null, handle: row ? handleFor(row) : null };
  });
}

/** Present people whose name must be asked (again): unknown ones, and those the live list shows with another name. */
export function staleNames(
  people: readonly { id: string; display_name: string; name_hidden?: boolean }[],
  cachedName: (id: string) => string | undefined,
  known: (id: string) => boolean,
): string[] {
  return people.filter((p) => !p.name_hidden && (!known(p.id) || cachedName(p.id) !== p.display_name)).map((p) => p.id);
}
