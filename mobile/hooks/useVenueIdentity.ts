/**
 * JChat 3.0 — how I am called at this venue (migration 301): read when the venue is known, after every change of mine and
 * whenever `reload` is called (entering the venue). Null = the server does not have the feature: no name row, no menu entry.
 */

import { useCallback, useEffect, useRef, useState } from 'react';

import { fetchVenueIdentity, subscribeVenueNameChanged } from '../services/venueNames';
import type { VenueIdentity } from '../utils/venueNames';

export function useVenueIdentity(businessId: string | null | undefined) {
  const [state, setState] = useState<{ businessId: string; identity: VenueIdentity } | null>(null);
  const seq = useRef(0);

  const reload = useCallback(async (): Promise<VenueIdentity | null> => {
    if (!businessId) return null;
    const request = ++seq.current;
    const identity = await fetchVenueIdentity(businessId);
    // a failed read keeps what was on screen
    if (request === seq.current && identity) setState({ businessId, identity });
    return identity;
  }, [businessId]);

  useEffect(() => {
    void reload();
    return subscribeVenueNameChanged((changed) => { if (changed === businessId) void reload(); });
  }, [businessId, reload]);

  return { identity: state && state.businessId === businessId ? state.identity : null, reload };
}
