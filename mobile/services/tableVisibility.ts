/**
 * JChat 3.0 — "Show my table" (migration 298): the calls. Nothing here shows anything or throws.
 * A null answer means "unknown": the server does not have migration 298, there is no session or the call failed.
 */

import { isSupabaseConfigured, supabase } from './supabase';
import { updateMySettings } from './userSettings';
import { parseTableVisibility, type TableVisibility } from '../utils/tableVisibility';

export async function fetchTableVisibility(): Promise<TableVisibility | null> {
  if (!isSupabaseConfigured) return null;
  try {
    const { data, error } = await supabase.rpc('my_table_visibility' as never);
    return error ? null : parseTableVisibility(data);
  } catch {
    return null;
  }
}

/** Owner or employee of the venue (they are never anchored to a table). */
export async function fetchIsVenueStaff(businessId: string, userId: string): Promise<boolean | null> {
  if (!isSupabaseConfigured || !businessId || !userId) return null;
  try {
    const { data, error } = await supabase.rpc('is_venue_staff', { p_business_id: businessId, p_user_id: userId });
    return error || typeof data !== 'boolean' ? null : data;
  } catch {
    return null;
  }
}

/** Saves through update_my_settings (it merges). False when it could not be saved: the caller must not go on as if a table were hidden. */
export async function saveTableSettings(patch: { tableVisibility?: 'on' | 'off'; tableDisclosureSeenAt?: true }): Promise<boolean> {
  try {
    await updateMySettings(patch);
    return true;
  } catch {
    return false;
  }
}
