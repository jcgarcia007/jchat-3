/**
 * JChat 3.0 — "I am at this table" (migration 291), kept off the screens: the table QR scanned on entry is sent to the server with
 * set_my_table; if the person has no presence yet (they scanned before the entry was confirmed) it is retried quietly (utils/tableSeat.ts)
 * and again as soon as the entry is confirmed. Nothing here shows anything or throws. The token only lives in memory, like services/venueTable.ts.
 */

import { clearMyTable, setMyTable } from './venuePresence';
import { nextTableSeatDelayMs } from '../utils/tableSeat';

let pendingToken: string | null = null;
let attempt = 0;
let timer: ReturnType<typeof setTimeout> | null = null;
let inFlight = false;

function cancelTimer(): void {
  if (timer !== null) clearTimeout(timer);
  timer = null;
}

async function tryOnce(): Promise<void> {
  const token = pendingToken;
  if (!token || inFlight) return;
  inFlight = true;
  let ok = false;
  try {
    ok = await setMyTable(token);
  } finally {
    inFlight = false;
  }
  if (pendingToken !== token) return; // replaced or released meanwhile
  if (ok) {
    pendingToken = null;
    attempt = 0;
    return;
  }
  const delay = nextTableSeatDelayMs(attempt);
  attempt += 1;
  if (delay === null) {
    pendingToken = null;
    return;
  }
  cancelTimer();
  timer = setTimeout(() => { timer = null; void tryOnce(); }, delay);
}

/** The person scanned a table QR in the venue: save it (retrying while they have no presence yet). A newer scan replaces an older one. */
export function claimMyTable(token: string | null | undefined): void {
  cancelTimer();
  attempt = 0;
  pendingToken = token ? token : null;
  if (pendingToken) void tryOnce();
}

/** The entry was just confirmed (presence exists now): try again right away if a table is still pending. */
export function retryMyTableNow(): void {
  if (!pendingToken) return;
  cancelTimer();
  void tryOnce();
}

/** The venue session ended (on purpose, by exit or expulsion): drop what is pending and forget the saved table. */
export function releaseMyTable(businessId: string | null | undefined): void {
  cancelTimer();
  pendingToken = null;
  attempt = 0;
  if (businessId) void clearMyTable(businessId);
}
