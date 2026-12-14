/**
 * JChat 3.0 — names at a venue (migration 301). The ONE place the app asks "how is this person called here?".
 * Without the migration everything answers as before (public profiles, no name row) and nothing shows an error.
 */

import { isSupabaseConfigured, supabase } from './supabase';
import { isMissingFunctionError } from '../utils/roomPresence';
import {
  identityError, mergeProfiles, parseVenueIdentity,
  type IdentityError, type PublicRow, type VenueIdentity, type VenueNameMode, type VenueNameRow,
} from '../utils/venueNames';

/** The server takes at most this many ids per call. */
const BATCH = 200;

type Rpc = (name: string, args: Record<string, unknown>) => Promise<{ data: unknown; error: { message?: string; code?: string; details?: string } | null }>;
const rpc: Rpc = (name, args) => supabase.rpc(name as never, args as never) as unknown as ReturnType<Rpc>;

const listeners = new Set<(businessId: string) => void>();

/** I changed my name at a venue: whoever paints it reads it again. */
export function subscribeVenueNameChanged(listener: (businessId: string) => void): () => void {
  listeners.add(listener);
  return () => { listeners.delete(listener); };
}

/** Mine at this venue; null when the server does not have the feature (or the call failed): no name row then. */
export async function fetchVenueIdentity(businessId: string): Promise<VenueIdentity | null> {
  if (!isSupabaseConfigured || !businessId) return null;
  try {
    const { data, error } = await rpc('my_venue_identity', { p_business: businessId });
    return error ? null : parseVenueIdentity(data);
  } catch {
    return null;
  }
}

export async function saveVenueIdentity(businessId: string, mode: VenueNameMode, nickname: string | null): Promise<{ identity: VenueIdentity } | { error: IdentityError }> {
  try {
    const { data, error } = await rpc('set_venue_identity', { p_business: businessId, p_mode: mode, p_nickname: nickname });
    const identity = error ? null : parseVenueIdentity(data);
    if (!identity) return { error: identityError(error) };
    listeners.forEach((listener) => listener(businessId));
    return { identity };
  } catch (error) {
    return { error: identityError(error) };
  }
}

/** The venue names of these people; null = the server has no migration 301 (show names as before). Throws on other failures. */
export async function fetchVenueNameRows(businessId: string, ids: readonly string[]): Promise<VenueNameRow[] | null> {
  const rows: VenueNameRow[] = [];
  for (let i = 0; i < ids.length; i += BATCH) {
    const { data, error } = await rpc('venue_names', { p_business: businessId, p_ids: ids.slice(i, i + BATCH) });
    if (error) {
      if (isMissingFunctionError(error)) return null;
      throw error;
    }
    rows.push(...((data ?? []) as VenueNameRow[]));
  }
  return rows;
}

/** Photo + venue name of each person (the chat's profile cache). Throws on failure, so the cache asks again later. */
export async function fetchVenueProfiles(businessId: string, ids: readonly string[]) {
  const [profiles, venue] = await Promise.all([
    supabase.from('public_profiles').select('id, username, display_name, avatar_url').in('id', [...ids]),
    fetchVenueNameRows(businessId, ids),
  ]);
  if (profiles.error) throw profiles.error;
  return mergeProfiles(ids, (profiles.data ?? []) as PublicRow[], venue);
}

/**
 * Names that REPLACE the public one on a venue surface outside the room (Match chats, notification labels). Null = the server
 * has no migration 301: keep the public name. A map (even empty, also after a failure) = use only what is in it.
 */
export async function venueNameOverrides(businessId: string, ids: readonly string[]): Promise<Map<string, string> | null> {
  const names = new Map<string, string>();
  try {
    const rows = await fetchVenueNameRows(businessId, ids);
    if (rows === null) return null;
    for (const row of rows) {
      const name = row.display_name?.trim() || (row.username ? `@${row.username}` : '');
      if (name) names.set(row.id, name);
    }
  } catch (error) {
    console.warn('[venueNames] names lookup failed', error);
  }
  return names;
}

/** id → name at this venue, for labels (Truth or Dare, Match). Empty on failure: the caller uses its generic word. */
export async function venueNameMap(businessId: string, ids: readonly string[]): Promise<Map<string, string>> {
  const names = new Map<string, string>();
  if (!isSupabaseConfigured || !businessId || ids.length === 0) return names;
  try {
    for (const profile of await fetchVenueProfiles(businessId, ids)) if (profile.name) names.set(profile.id, profile.name);
  } catch (error) {
    console.warn('[venueNames] names lookup failed', error);
  }
  return names;
}
