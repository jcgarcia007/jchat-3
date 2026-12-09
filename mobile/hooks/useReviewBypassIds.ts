import { useFocusEffect } from '@react-navigation/native';
import { useCallback, useEffect, useSyncExternalStore } from 'react';

import { useAuth } from '../context/AuthContext';
import { reviewBypassStore } from '../services/reviewMode';
import { subscribeForeground } from '../utils/foregroundEvents';

/** Plain screen focus asks again only if the last answer is older than this (a normal user costs at most one tiny call per 30 s). */
export const FOCUS_MAX_AGE_MS = 30_000;
/** Opening a card that would block by distance rechecks, but not more than once per this (flicking through cards is one call). */
export const CARD_RECHECK_MAX_AGE_MS = 5_000;

/**
 * The venues the server lets this person into from anywhere (review group); empty for everybody else.
 * One list shared by every screen; it is asked again on: screen focus, the app returning to the foreground, and sign-in / account change
 * (AuthContext clears it first). Components re-render when it changes, so a card that was blocked unblocks without being remounted.
 */
export function useReviewBypassIds(): ReadonlySet<string> {
  const { session } = useAuth();
  const userId = session?.user?.id ?? null;
  const ids = useSyncExternalStore(reviewBypassStore.subscribe, reviewBypassStore.getSnapshot, reviewBypassStore.getSnapshot);

  // Mount, tab/screen focus and account change (the callback changes with userId, so it runs again for the new account).
  useFocusEffect(
    useCallback(() => {
      if (userId) void reviewBypassStore.refresh({ maxAgeMs: FOCUS_MAX_AGE_MS });
    }, [userId]),
  );

  // Back from the background: the review switch may have been turned on meanwhile.
  useEffect(() => {
    if (!userId) return undefined;
    return subscribeForeground(() => { void reviewBypassStore.refresh({ maxAgeMs: 0 }); });
  }, [userId]);

  return ids;
}

/**
 * Safety net: a card that WOULD block by distance asks the server once more (throttled) before the block is left in place. The server
 * stays the judge — this only refreshes the list; if the venue appears in it the card unblocks by itself, otherwise nothing changes.
 */
export function useReviewBypassRecheck(businessId: string | null | undefined, wouldBlock: boolean): void {
  const { session } = useAuth();
  const userId = session?.user?.id ?? null;
  useEffect(() => {
    if (!userId || !businessId || !wouldBlock) return;
    void reviewBypassStore.refresh({ maxAgeMs: CARD_RECHECK_MAX_AGE_MS });
  }, [userId, businessId, wouldBlock]);
}
