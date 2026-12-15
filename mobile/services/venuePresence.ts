/**
 * JChat 3.0 — the venue-presence calls of migration 237 (Paso 0): people counts, session end, session resume.
 *
 * The database functions may not exist yet (the migration is applied by Juan, not by the app): every call here NEVER
 * throws, treats any failure as "not available", and logs the first failure of each function once (not on every map
 * refresh). The app keeps working without them: the counts stay 0, a confirmed exit still ends the session locally,
 * and a re-entry just shows what the server already shows.
 */

import { isSupabaseConfigured, supabase } from './supabase';
import { limitCountIds, parsePeopleCounts } from '../utils/venuePeople';
import { bestEffortWithin } from '../utils/bestEffort';
import { isMissingFunctionError, parsePresentRows, type PresentPerson } from '../utils/roomPresence';

const warned = new Set<string>();

function warnOnce(fn: string, detail: unknown): void {
  if (warned.has(fn)) return;
  warned.add(fn);
  const message = detail && typeof detail === 'object' && 'message' in detail ? (detail as { message: string }).message : String(detail);
  console.warn(`[venue] ${fn} is not available yet (logged once): ${message}`);
}

/**
 * People in each of these venues now, as { business_id: people } (a venue with nobody is simply absent). Null when the
 * call fails or the function does not exist (the caller keeps 0 and does not retry on a timer). Never throws.
 */
export async function fetchPeopleCounts(businessIds: readonly string[]): Promise<Record<string, number> | null> {
  const ids = limitCountIds(businessIds);
  if (!isSupabaseConfigured || ids.length === 0) return {};
  try {
    const { data, error } = await supabase.rpc('venue_people_counts', { p_business_ids: ids });
    if (error) {
      warnOnce('venue_people_counts', error);
      return null;
    }
    return parsePeopleCounts(data);
  } catch (err) {
    warnOnce('venue_people_counts', err);
    return null;
  }
}

/**
 * The exit was CONFIRMED (three good readings outside): the server hides the venue's ephemeral content for an hour
 * and purges it later. Resolves true when the call went through. Never throws.
 */
export async function endVenueSessionOnServer(businessId: string): Promise<boolean> {
  if (!isSupabaseConfigured) return false;
  try {
    const { error } = await supabase.rpc('venue_session_end', { p_business_id: businessId, p_reason: 'outside_radius' });
    if (error) {
      warnOnce('venue_session_end', error);
      return false;
    }
    return true;
  } catch (err) {
    warnOnce('venue_session_end', err);
    return false;
  }
}

/**
 * Entering the venue again: resolves true when the server gave back a pending exit (the hidden history is visible
 * again), false in any other case, also when the function does not exist. Never throws.
 */
export async function resumeVenueSessionOnServer(businessId: string): Promise<boolean> {
  if (!isSupabaseConfigured) return false;
  try {
    const { data, error } = await supabase.rpc('venue_session_resume', { p_business_id: businessId });
    if (error) {
      warnOnce('venue_session_resume', error);
      return false;
    }
    return data === true;
  } catch (err) {
    warnOnce('venue_session_resume', err);
    return false;
  }
}

/**
 * Migration 291: the same list with the table each person chose to share, and without the name of those who hid it. When the
 * function is not on the server yet (the app can ship before the migration) it falls back to room_present_users. Null when the
 * call fails (keep the last list). Never throws.
 */
export async function fetchRoomPresentPeople(roomId: string, fallbackName: string): Promise<PresentPerson[] | null> {
  if (!isSupabaseConfigured || !roomId) return null;
  try {
    const { data, error } = await supabase.rpc('room_present_people' as never, { p_room: roomId } as never);
    if (error) {
      if (isMissingFunctionError(error)) return fetchRoomPresentUsers(roomId, fallbackName);
      warnOnce('room_present_people', error);
      return null;
    }
    return parsePresentRows(data, fallbackName);
  } catch (err) {
    warnOnce('room_present_people', err);
    return null;
  }
}

/**
 * Migration 303: "Leave the venue" — removes my presence in every room of the venue, the room I was looking at and my table.
 * Resolves false on any failure or after 3 s (the app leaves anyway; the presence then expires by itself). Never throws.
 */
export async function leaveVenueOnServer(businessId: string): Promise<boolean> {
  if (!isSupabaseConfigured || !businessId) return false;
  return bestEffortWithin(() => supabase.rpc('leave_venue' as never, { p_business: businessId } as never), 3000);
}

/**
 * Migration 291: "I am at this table" (the QR token the person scanned). Resolves true when saved; false on any failure
 * (not present yet, invalid token, function missing…). Never throws, never shows anything.
 */
export async function setMyTable(token: string): Promise<boolean> {
  if (!isSupabaseConfigured || !token) return false;
  try {
    const { error } = await supabase.rpc('set_my_table' as never, { p_token: token } as never);
    return !error;
  } catch {
    return false;
  }
}

/** Migration 291: forget my table in this venue (leaving the venue). Never throws. */
export async function clearMyTable(businessId: string): Promise<void> {
  if (!isSupabaseConfigured || !businessId) return;
  try {
    // Signing out ends the venue session too: without a session this would only get a 401 (the seat expires on the server).
    const { data } = await supabase.auth.getSession();
    if (!data.session) return;
    await supabase.rpc('clear_my_table' as never, { p_business: businessId } as never);
  } catch {
    // Best effort: the seat expires with the venue session anyway.
  }
}

/**
 * Migration 282: who is in the room, only for someone who can be in it right now (otherwise an empty list). Ask with the
 * venue's entry room: the current geo-presence exists for that one. Null when the call fails (keep the last list).
 */
export async function fetchRoomPresentUsers(roomId: string, fallbackName: string): Promise<PresentPerson[] | null> {
  if (!isSupabaseConfigured || !roomId) return null;
  try {
    const { data, error } = await supabase.rpc('room_present_users' as never, { p_room: roomId } as never);
    if (error) {
      warnOnce('room_present_users', error);
      return null;
    }
    return parsePresentRows(data, fallbackName);
  } catch (err) {
    warnOnce('room_present_users', err);
    return null;
  }
}
