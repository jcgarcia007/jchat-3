/**
 * JChat 3.0 — "Show my table" for the chat screen: what the server says about me (and whether I am staff here), only when the person
 * came in through a table. `touched` is what they set on the switch of the entry sheet or of the one-time sheet.
 */

import { useCallback, useEffect, useState } from 'react';

import { fetchIsVenueStaff, fetchTableVisibility, saveTableSettings } from '../services/tableVisibility';
import { disclosurePatch, hidesTableNow, sheetTableOn, type TableVisibility } from '../utils/tableVisibility';

export function useTableVisibility(input: { businessId: string | null; userId: string | undefined; tableLabel: string | undefined; revision?: number }) {
  // `revision`: the entry sheet came up again, so ask the server again (it may have changed in Settings).
  const { businessId, userId, tableLabel, revision = 0 } = input;
  const key = businessId && userId && tableLabel ? `${businessId}:${userId}:${tableLabel}` : null;
  const [answer, setAnswer] = useState<{ key: string; state: TableVisibility | null; staff: boolean | null } | null>(null);
  const [touched, setTouched] = useState<boolean | null>(null);
  // Closing the notice closes it even when saving fails, except when it had to hide a table that is being shown.
  const [closedKey, setClosedKey] = useState<string | null>(null);

  useEffect(() => {
    if (!key || !businessId || !userId) return undefined;
    let alive = true;
    void Promise.all([fetchTableVisibility(), fetchIsVenueStaff(businessId, userId)]).then(([state, staff]) => {
      if (alive) setAnswer({ key, state, staff });
    });
    return () => {
      alive = false;
    };
  }, [key, businessId, userId, revision]);

  const current = key && answer?.key === key ? answer : null;
  const state = current?.state ?? null;
  const staff = current?.staff ?? null;

  const hiding = staff === false && hidesTableNow(touched, state);

  /** "Enter" / "Done": the notice was seen (and the choice, if they touched the switch). False: their table is still shown. */
  const acknowledge = useCallback(async (): Promise<boolean> => {
    if (!key || !state || staff !== false) return true;
    if (!hiding) setClosedKey(key);
    const saved = await saveTableSettings(disclosurePatch(touched));
    if (!saved) return !hiding;
    setClosedKey(key);
    setAnswer({ key, staff, state: { disclosed: true, choice: touched === null ? state.choice : touched ? 'on' : 'off', visible: touched ?? sheetTableOn(state) } });
    return true;
  }, [key, state, staff, touched, hiding]);

  /** Back on the one-time sheet: closes it without accepting anything. */
  const dismiss = useCallback((): void => setClosedKey(key), [key]);
  const closed = !!key && closedKey === key;
  /** The entry sheet was cancelled: forget a switch that was moved but not saved. */
  const reset = useCallback((): void => setTouched(null), []);

  return { state, staff, closed, on: touched ?? (state ? sheetTableOn(state) : true), setOn: setTouched, hiding, acknowledge, dismiss, reset };
}
