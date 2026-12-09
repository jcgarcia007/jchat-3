/**
 * JChat 3.0 — review mode, app side: the two calls the app makes (migration 262). Everything else is decided on the server.
 *   review_bypass_businesses()  the venues for which the caller has the bypass right now (empty for every real user)
 *   review_join_room(room)      enters a group venue's room without coordinates (false for everyone else; writes nothing then)
 */

import { createReviewBypassStore } from '../utils/reviewBypassStore';
import { isSupabaseConfigured, supabase } from './supabase';

/** Never rejects: null = the call failed (the store keeps what it had), [] = no venue (the normal rules apply). */
async function fetchBypassList(): Promise<string[] | null> {
  if (!isSupabaseConfigured) return [];
  try {
    const { data, error } = await supabase.rpc('review_bypass_businesses' as never);
    if (error || !Array.isArray(data)) return null;
    return (data as unknown[]).filter((v): v is string => typeof v === 'string');
  } catch {
    return null;
  }
}

/** The one list every screen shares (see utils/reviewBypassStore.ts for the rules: no 5-minute cache, cleared on account change). */
export const reviewBypassStore = createReviewBypassStore(fetchBypassList);

/** Sign-in, sign-out or another account: forget the list so the next account never inherits it. */
export function clearReviewModeCache(): void {
  reviewBypassStore.clear();
}

/** True when the server let the person into the room without coordinates. Never rejects. */
export async function joinRoomForReview(roomId: string): Promise<boolean> {
  if (!isSupabaseConfigured) return false;
  try {
    const { data, error } = await supabase.rpc('review_join_room' as never, { _room_id: roomId } as never);
    return !error && data === true;
  } catch {
    return false;
  }
}
