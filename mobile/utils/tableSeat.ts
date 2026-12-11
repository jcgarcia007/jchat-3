/**
 * JChat 3.0 — retry schedule for "I am at this table" (set_my_table, migration 291). Pure: no I/O, runs in Node tests.
 *
 * Scanning a table's QR can happen BEFORE the person has presence in the venue (the entry gate confirms it a moment later): the server
 * answers `not_present` and the app tries again a few times, quietly, and also right after the entry is confirmed. After the last
 * delay it gives up until the next scan.
 */
export const TABLE_SEAT_RETRY_DELAYS_MS: readonly number[] = [3_000, 10_000, 30_000, 90_000, 240_000];

/** Delay before retry number `attempt` (0 = the first retry after the first failure), or null when there are no more. */
export function nextTableSeatDelayMs(attempt: number): number | null {
  return attempt >= 0 && attempt < TABLE_SEAT_RETRY_DELAYS_MS.length ? TABLE_SEAT_RETRY_DELAYS_MS[attempt] : null;
}
