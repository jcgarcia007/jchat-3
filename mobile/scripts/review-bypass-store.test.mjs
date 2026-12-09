// Run from mobile/:  node --test scripts/review-bypass-store.test.mjs
// APP-R1: the map card blocked the review group because the list of bypass venues was asked once at mount and cached empty for 5 minutes.
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (rel) => readFileSync(new URL(rel, import.meta.url), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'review-bypass-'));
const load = async (name, rel) => {
  const file = join(dir, `${name}.mjs`);
  writeFileSync(file, ts.transpileModule(read(rel), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
  return import(pathToFileURL(file).href);
};
const { createReviewBypassStore } = await load('store', '../utils/reviewBypassStore.ts');
const { insideRadiusForCard } = await load('reviewMode', '../utils/reviewMode.ts');

/** A fetcher whose answers the test scripts; `calls` counts server asks. */
function harness(answers) {
  const h = { calls: 0, t: 1_000_000 };
  const queue = [...answers];
  h.store = createReviewBypassStore(async () => {
    h.calls += 1;
    const next = queue.length > 1 ? queue.shift() : queue[0];
    if (next instanceof Error) throw next;
    return next;
  }, () => h.t);
  return h;
}
const deferred = () => { let resolve; const promise = new Promise((r) => { resolve = r; }); return { promise, resolve }; };

test('(a) an empty list at mount, then the venue appears: subscribers hear it and the card stops blocking without remounting', async () => {
  const h = harness([[], ['b1']]);
  let heard = 0;
  h.store.subscribe(() => { heard += 1; });
  await h.store.refresh({ maxAgeMs: 30_000 });
  assert.equal(insideRadiusForCard(false, 'b1', h.store.getSnapshot()), false, 'still blocked: the server said no venue');
  h.t += 1_000;
  await h.store.refresh({ maxAgeMs: 0 }); // foreground / sign-in / card recheck
  assert.equal(heard, 1);
  assert.equal(insideRadiusForCard(false, 'b1', h.store.getSnapshot()), null, 'the same card now lets the server decide');
});

test('(a2) the review switch turned OFF later takes the right away again', async () => {
  const h = harness([['b1'], []]);
  await h.store.refresh();
  assert.equal(h.store.getSnapshot().has('b1'), true);
  await h.store.refresh();
  assert.equal(h.store.getSnapshot().size, 0);
});

test('(b) account change: clear() empties at once, account B does not inherit A, and a late answer for A is dropped', async () => {
  const slow = deferred();
  let n = 0;
  const store = createReviewBypassStore(() => { n += 1; return n === 1 ? Promise.resolve(['b1']) : n === 2 ? slow.promise : Promise.resolve([]); });
  await store.refresh();
  assert.equal(store.getSnapshot().has('b1'), true, 'account A has the venue');
  const pendingA = store.refresh({ maxAgeMs: 0 }); // A asks again…
  store.clear(); // …and the person signs out / switches to B before the answer comes
  assert.equal(store.getSnapshot().size, 0, 'B starts empty');
  slow.resolve(['b1', 'b2']); // A's late answer
  await pendingA;
  assert.equal(store.getSnapshot().size, 0, "A's late answer never lands in B");
  await store.refresh(); // B's own ask
  assert.equal(store.getSnapshot().size, 0);
  assert.equal(n, 3);
});

test('(b2) clear() on an already-empty list is silent (no re-render storm at sign-in)', () => {
  const h = harness([[]]);
  let heard = 0;
  h.store.subscribe(() => { heard += 1; });
  h.store.clear();
  h.store.clear();
  assert.equal(heard, 0);
});

test('(c) an empty answer is trusted only for the age the caller allows, never minutes; an error is not an answer', async () => {
  const h = harness([[], ['b1']]);
  await h.store.refresh({ maxAgeMs: 30_000 });
  assert.equal(h.calls, 1);
  h.t += 10_000;
  await h.store.refresh({ maxAgeMs: 30_000 });
  assert.equal(h.calls, 1, 'within the focus window: no call');
  h.t += 21_000; // 31 s after the answer
  await h.store.refresh({ maxAgeMs: 30_000 });
  assert.equal(h.calls, 2, 'after 30 s it asks again and finds the venue');
  assert.equal(h.store.getSnapshot().has('b1'), true);

  const e = harness([new Error('network'), ['b1']]);
  await e.store.refresh({ maxAgeMs: 30_000 });
  assert.equal(e.store.getSnapshot().size, 0);
  await e.store.refresh({ maxAgeMs: 30_000 }); // right after the failure
  assert.equal(e.calls, 2, 'a failure is not kept: the next call asks again even inside the window');
  assert.equal(e.store.getSnapshot().has('b1'), true);

  const keep = harness([['b1'], null]);
  await keep.store.refresh();
  await keep.store.refresh(); // null = the RPC failed
  assert.equal(keep.store.getSnapshot().has('b1'), true, 'a failed refresh does not wipe a good list');
});

test('callers at the same moment share ONE request (map + card sheet + foreground)', async () => {
  const h = harness([['b1']]);
  await Promise.all([h.store.refresh({ maxAgeMs: 30_000 }), h.store.refresh({ maxAgeMs: 0 }), h.store.refresh({ maxAgeMs: 5_000 })]);
  assert.equal(h.calls, 1);
});

test('(d) a normal user outside the radius stays blocked; nothing of the review list is visible to them', async () => {
  const h = harness([[]]);
  await h.store.refresh();
  assert.equal(insideRadiusForCard(false, 'b1', h.store.getSnapshot()), false);
  assert.equal(insideRadiusForCard(true, 'b1', h.store.getSnapshot()), true);
  assert.equal(insideRadiusForCard(null, 'b1', h.store.getSnapshot()), null);
  assert.equal(h.store.getSnapshot().size, 0);
});

test('(e) card recheck: throttled to one ask per 5 s, so flicking through blocked cards is one call; a normal user costs one tiny call', async () => {
  const h = harness([[]]);
  await h.store.refresh({ maxAgeMs: 30_000 }); // screen focus
  const FIVE = 5_000;
  h.t += 1_000;
  await h.store.refresh({ maxAgeMs: FIVE }); // card 1 (blocked by distance)
  assert.equal(h.calls, 1, 'answered 1 s ago: no extra call');
  h.t += 6_000;
  await h.store.refresh({ maxAgeMs: FIVE }); // card 2, 7 s later
  assert.equal(h.calls, 2);
  await h.store.refresh({ maxAgeMs: FIVE }); // card 3 immediately
  assert.equal(h.calls, 2);
});

test('(e2) the safety net cannot widen anything for a normal user: still empty after the recheck → still blocked', async () => {
  const h = harness([[]]);
  await h.store.refresh({ maxAgeMs: 5_000 });
  assert.equal(insideRadiusForCard(false, 'b1', h.store.getSnapshot()), false);
});

// ── wiring (static, like the other review-mode tests) ───────────────────────────
const hook = read('../hooks/useReviewBypassIds.ts');
const auth = read('../context/AuthContext.tsx');
const svc = read('../services/reviewMode.ts');

test('the hook reads the shared store, refreshes on focus and on foreground, and is keyed by the signed-in user', () => {
  assert.match(hook, /useSyncExternalStore\(reviewBypassStore\.subscribe/);
  assert.match(hook, /useFocusEffect\(/);
  assert.match(hook, /subscribeForeground\(/);
  assert.match(hook, /maxAgeMs: 0/);
  assert.doesNotMatch(hook, /useEffect\(\(\) => \{[^}]*fetchReviewBypassIds/, 'no more one-shot ask at mount');
});

test('signing in, signing out or switching account clears the list BEFORE any screen asks (layout effect runs before passive effects)', () => {
  assert.match(auth, /useLayoutEffect\(\(\) => \{ clearReviewModeCache\(\); \}, \[session\?\.user\?\.id\]\)/);
  assert.match(auth, /import \{ clearReviewModeCache \} from '\.\.\/services\/reviewMode'/);
});

test('the service has no 5-minute cache any more and is the only place that calls the RPC', () => {
  assert.doesNotMatch(svc, /CACHE_MS|5 \* 60/);
  assert.match(svc, /createReviewBypassStore\(fetchBypassList\)/);
  assert.match(svc, /review_bypass_businesses/);
});

test('both cards (map pin and the sheet used by Offers) feed insideRadiusForCard from the shared list and recheck when they would block', () => {
  for (const f of ['../screens/map/MapScreen.tsx', '../components/map/BusinessCardSheet.tsx']) {
    const src = read(f);
    assert.match(src, /useReviewBypassIds\(\)/, f);
    assert.match(src, /insideRadiusForCard\(/, f);
    assert.match(src, /useReviewBypassRecheck\(.*inside_radius === false\)/, f);
  }
  assert.match(read('../screens/offers/OffersScreen.tsx'), /<BusinessCardSheet /, 'Offers opens the same sheet');
});

test('the server stays the judge: the card never enters by itself and the gate still asks the server', () => {
  assert.match(read('../screens/chat/useGeofenceGate.ts'), /joinRoomForReview\(roomId\)/);
  assert.doesNotMatch(hook, /joinRoomForReview|check_geofence/);
});
