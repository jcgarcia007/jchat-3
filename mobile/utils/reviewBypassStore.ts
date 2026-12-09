/**
 * JChat 3.0 — review mode, app side: the list of venues the SERVER lets this person into from anywhere (review group), kept in one
 * place that every screen shares. Pure (no React, no Supabase) so it can be tested; services/reviewMode.ts plugs the RPC in.
 *
 * Why a shared store instead of a hook-local copy: the Map tab stays mounted for the whole session, so a list asked once at mount
 * (before sign-in, with another account, or before the review switch was on) stayed empty forever and the card blocked the reviewer.
 *
 * Rules:
 *  - `refresh({ maxAgeMs })` asks the server unless the last answer is younger than maxAgeMs (0 = always ask). Callers pick the age:
 *    sign-in / foreground / card recheck are short, plain screen focus is longer. Several callers at once share ONE request.
 *  - an EMPTY answer replaces the list (the server took the right away) but is only trusted for maxAgeMs, never "5 minutes";
 *    an ERROR keeps what we had and does not count as an answer, so the next call asks again.
 *  - `clear()` (account change, sign-out) empties the list at once and drops any request still in flight, so a late answer for the
 *    previous account can never land in the next one.
 */

export type ReviewBypassFetcher = () => Promise<readonly string[] | null>; // null = the call failed

export interface ReviewBypassStore {
  getSnapshot(): ReadonlySet<string>;
  subscribe(listener: () => void): () => void;
  refresh(opts?: { maxAgeMs?: number }): Promise<ReadonlySet<string>>;
  clear(): void;
}

const NONE: ReadonlySet<string> = new Set();

export function createReviewBypassStore(fetchIds: ReviewBypassFetcher, now: () => number = Date.now): ReviewBypassStore {
  let ids: ReadonlySet<string> = NONE;
  let answeredAt: number | null = null; // when the server last answered (empty or not); null = never / cleared
  let generation = 0; // bumped by clear(): answers of an older generation are dropped
  let inflight: Promise<ReadonlySet<string>> | null = null;
  const listeners = new Set<() => void>();

  const notify = () => listeners.forEach((l) => l());
  const sameSet = (a: ReadonlySet<string>, b: ReadonlySet<string>) => a.size === b.size && [...a].every((v) => b.has(v));

  return {
    getSnapshot: () => ids,
    subscribe(listener) {
      listeners.add(listener);
      return () => { listeners.delete(listener); };
    },
    refresh(opts) {
      const maxAgeMs = opts?.maxAgeMs ?? 0;
      if (answeredAt !== null && maxAgeMs > 0 && now() - answeredAt < maxAgeMs) return Promise.resolve(ids);
      if (inflight) return inflight;
      const mine = generation;
      const request: Promise<ReadonlySet<string>> = fetchIds()
        .catch(() => null)
        .then((list) => {
          if (mine !== generation) return ids; // the account changed while we were asking
          if (list === null) return ids; // failure: keep the list, do not count it as an answer
          const next: ReadonlySet<string> = list.length > 0 ? new Set(list) : NONE;
          answeredAt = now();
          if (!sameSet(ids, next)) {
            ids = next;
            notify();
          }
          return ids;
        })
        .finally(() => { if (inflight === request) inflight = null; });
      inflight = request;
      return request;
    },
    clear() {
      generation += 1;
      inflight = null;
      answeredAt = null;
      if (ids.size > 0) {
        ids = NONE;
        notify();
      }
    },
  };
}
