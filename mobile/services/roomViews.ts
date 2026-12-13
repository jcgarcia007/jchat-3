/**
 * JChat 3.0 — the people of a table's subchat (migration 299): which room is on screen, and the list with its two groups.
 * Nothing here shows anything or throws; without a session no call is made.
 */

import { isSupabaseConfigured, supabase } from './supabase';
import { fetchRoomPresentPeople } from './venuePresence';
import { isMissingFunctionError, type PresentPerson } from '../utils/roomPresence';
import { parseTableRoomRows } from '../utils/tableRoomPeople';

async function hasSession(): Promise<boolean> {
  if (!isSupabaseConfigured) return false;
  try {
    const { data } = await supabase.auth.getSession();
    return !!data.session;
  } catch {
    return false;
  }
}

export async function touchRoomView(roomId: string): Promise<void> {
  if (!roomId || !(await hasSession())) return;
  try {
    await supabase.rpc('touch_room_view' as never, { p_room: roomId } as never);
  } catch {
    // Best effort: the view expires on the server after 3 minutes.
  }
}

export async function clearRoomView(): Promise<void> {
  if (!(await hasSession())) return;
  try {
    await supabase.rpc('clear_room_view' as never);
  } catch {
    // Best effort, same as above.
  }
}

/**
 * room_people_tables for the room on screen. A server without migration 299 answers as before (room_present_people, no groups).
 * Null when the call fails (keep the last list).
 */
export async function fetchTableRoomPeople(roomId: string, anchorRoomId: string, fallbackName: string): Promise<PresentPerson[] | null> {
  if (!isSupabaseConfigured || !roomId) return null;
  try {
    const { data, error } = await supabase.rpc('room_people_tables' as never, { p_room: roomId } as never);
    if (error) {
      return isMissingFunctionError(error) ? fetchRoomPresentPeople(anchorRoomId, fallbackName) : null;
    }
    return parseTableRoomRows(data, fallbackName);
  } catch {
    return null;
  }
}
