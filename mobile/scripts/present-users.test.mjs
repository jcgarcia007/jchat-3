// Who is in the venue's chat: the server's list (migration 282, hooks/useRoomPresence.ts), the presence channel only as a
// signal with no identities (MOB-1), the poller, and migration 243 (still on the server for builds 18/19).
// Run from mobile/:  node --test scripts/present-users.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'present-users-'));
const opts = { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } };
for (const name of ['roomPresence', 'presentPoller']) writeFileSync(join(dir, `${name}.mjs`), ts.transpileModule(read(`utils/${name}.ts`), opts).outputText);
const { PRESENCE_SIGNAL_PAYLOAD, PRESENCE_SIGNAL_DEBOUNCE_MS, presenceConnectionKey, parsePresentRows, createSignalDebounce, withOwnerSelf } = await import(pathToFileURL(join(dir, 'roomPresence.mjs')).href);
const { createPresentPoller, PRESENT_POLL_INTERVAL_MS, PRESENT_POLL_MIN_GAP_MS } = await import(pathToFileURL(join(dir, 'presentPoller.mjs')).href);

// ── nothing about a person travels on a public channel ──────────────────────────────────────────────────────
const PERSON = /user_?id|userId|display_?name|username|avatar|nickname|incognito|email|phone|\btoken\b|\blat\b|\blng\b/i;
const code = (p) => read(p).replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');

test('the tracked payload is constant and the connection key is random, not personal', () => {
  assert.deepEqual(PRESENCE_SIGNAL_PAYLOAD, { s: 1 });
  assert.ok(Object.isFrozen(PRESENCE_SIGNAL_PAYLOAD));
  assert.match(presenceConnectionKey(), /^c-[a-z0-9]{16}$/);
  assert.notEqual(presenceConnectionKey(), presenceConnectionKey());
});

test('presence channels: only the constant is tracked, the key is the random one, nothing incoming is read', () => {
  const hook = code('screens/chat/usePresenceChannels.ts');
  const tracked = [...hook.matchAll(/\.track\(([^)]*)\)/g)].map((m) => m[1]);
  assert.ok(tracked.length >= 3);
  assert.deepEqual([...new Set(tracked)], ['PRESENCE_SIGNAL_PAYLOAD']);
  assert.match(hook, /const key = presenceConnectionKey\(\);\s*const channel = supabase\.channel\(name, \{ config: \{ presence: \{ key \} \} \}\);/);
  assert.equal(hook.match(/presenceState\(\)/g).length, 1);
  assert.match(hook, /entry\.key in entry\.channel\.presenceState\(\)/);
  assert.doesNotMatch(hook, PERSON);
});

test('broadcasts: the map reaction carries no person, and an incoming one is rebuilt without extra fields', () => {
  const svc = code('services/mapReactions.ts');
  const payload = svc.match(/const broadcastPayload: MapReactionBroadcastPayload = \{([\s\S]*?)\};/)[1];
  assert.deepEqual(payload.split(',').map((x) => x.trim()).filter(Boolean), ['emoji', 'businessId', 'roomId', 'sentAt']);
  assert.doesNotMatch(svc.match(/interface MapReactionBroadcastPayload \{([\s\S]*?)\}/)[1], PERSON);
  assert.match(svc, /cb\(\{ emoji: payload\.emoji, businessId: payload\.businessId, roomId: payload\.roomId, sentAt: payload\.sentAt \}\);/);
});

test('no other file of the app publishes on a Realtime channel', () => {
  const offenders = [];
  for (const top of ['components', 'context', 'hooks', 'screens', 'services', 'utils']) {
    for (const name of readdirSync(new URL(`../${top}`, import.meta.url), { recursive: true })) {
      const file = `${top}/${name}`;
      if (!/\.tsx?$/.test(file)) continue;
      if (/\.track\(\s*[A-Za-z{]|type:\s*'broadcast'|presence:\s*\{\s*key/.test(code(file))) offenders.push(file);
    }
  }
  // Sentry-like `.track(` helpers would show up here too: any new publisher must be reviewed and covered above.
  assert.deepEqual(offenders.sort(), ['screens/chat/usePresenceChannels.ts', 'services/mapReactions.ts']);
});

// ── the list from the server ────────────────────────────────────────────────────────────────────────────────
test('rows: name falls back to username and then to the generic one; duplicates and broken rows are skipped', () => {
  assert.deepEqual(parsePresentRows([
    { id: 'a', username: 'ana', display_name: 'Ana', avatar_url: 'https://x/a.jpg' },
    { id: 'b', username: 'beto', display_name: null, avatar_url: null },
    { id: 'c', username: null, display_name: ' ', avatar_url: '' },
    { id: 'a', username: 'dup' },
    { username: 'no id' },
  ], 'Someone'), [
    { id: 'a', display_name: 'Ana', avatar_url: 'https://x/a.jpg', name_hidden: false, table_label: null },
    { id: 'b', display_name: 'beto', avatar_url: null, name_hidden: false, table_label: null },
    { id: 'c', display_name: 'Someone', avatar_url: null, name_hidden: true, table_label: null },
  ]);
  assert.deepEqual(parsePresentRows([], 'x'), [], 'an empty list is a normal answer');
  assert.equal(parsePresentRows(null, 'x'), null);
});

test('debounce: many channel events make one call after the delay; cancel drops it', () => {
  const timers = [];
  let runs = 0;
  const d = createSignalDebounce(() => { runs += 1; }, (fn, ms) => timers.push({ fn, ms }), () => timers.pop());
  d.signal(); d.signal(); d.signal();
  assert.equal(timers.length, 1);
  assert.equal(timers[0].ms, PRESENCE_SIGNAL_DEBOUNCE_MS);
  assert.ok(PRESENCE_SIGNAL_DEBOUNCE_MS >= 1000 && PRESENCE_SIGNAL_DEBOUNCE_MS <= 2000);
  timers.pop().fn();
  assert.equal(runs, 1);
  d.signal();
  d.cancel();
  assert.equal(timers.length, 0);
});

// ── the poller: no calls when the room is closed or the app is in the background ─────────────────────────────
function harness({ foreground = true, intervalMs, minGapMs } = {}) {
  let now = 0;
  let isForeground = foreground;
  const calls = [];
  const results = [];
  const timers = new Map();
  let nextId = 1;
  let resolveCurrent = null;
  const poller = createPresentPoller({
    fetch: () => {
      calls.push(now);
      return new Promise((resolve) => { resolveCurrent = resolve; });
    },
    isForeground: () => isForeground,
    onResult: (r) => results.push(r),
    now: () => now,
    setTimer: (fn, ms) => { const id = nextId++; timers.set(id, { fn, at: now + ms, repeat: null }); return id; },
    clearTimer: (id) => timers.delete(id),
    setRepeat: (fn, ms) => { const id = nextId++; timers.set(id, { fn, at: now + ms, repeat: ms }); return id; },
    clearRepeat: (id) => timers.delete(id),
    intervalMs,
    minGapMs,
  });
  const advance = async (ms) => {
    const target = now + ms;
    for (;;) {
      const due = [...timers.entries()].filter(([, t]) => t.at <= target).sort((a, b) => a[1].at - b[1].at)[0];
      if (!due) break;
      const [id, t] = due;
      now = t.at;
      if (t.repeat) t.at += t.repeat; else timers.delete(id);
      t.fn();
      await Promise.resolve();
    }
    now = target;
  };
  const answer = async (value) => { resolveCurrent(value); resolveCurrent = null; await new Promise((r) => setImmediate(r)); };
  return { poller, calls, results, advance, answer, setForeground: (v) => { isForeground = v; }, timers, get now() { return now; } };
}

test('poller: nothing happens before start() (the room is not open) and nothing after stop() (unmounted)', async () => {
  const h = harness();
  h.poller.trigger();
  await h.advance(PRESENT_POLL_INTERVAL_MS * 3);
  assert.equal(h.calls.length, 0, 'never started: no call');
  h.poller.start();
  assert.equal(h.calls.length, 1, 'starting asks once');
  await h.answer(['x']);
  h.poller.stop();
  assert.equal(h.timers.size, 0, 'stop clears the interval and any pending call');
  h.poller.trigger();
  await h.advance(PRESENT_POLL_INTERVAL_MS * 3);
  assert.equal(h.calls.length, 1, 'stopped: no more calls');
});

test('poller: no call while the app is in the background; it asks again when it comes back', async () => {
  const h = harness({ foreground: false });
  h.poller.start();
  assert.equal(h.calls.length, 0, 'started in the background: no call');
  await h.advance(PRESENT_POLL_INTERVAL_MS * 5);
  assert.equal(h.calls.length, 0, 'the 60 s ticks in the background make no call either');
  h.setForeground(true);
  h.poller.trigger(); // AppState → 'active'
  assert.equal(h.calls.length, 1, 'back in the foreground: one call');
});

test('poller: every 60 s in the foreground, never two at once, minimum gap kept (a trailing call instead of a dropped one)', async () => {
  const h = harness();
  h.poller.start();
  assert.equal(h.calls.length, 1);
  h.poller.trigger(); // a call is in flight: ignored
  assert.equal(h.calls.length, 1);
  await h.answer(['a']);
  h.poller.trigger(); // 0 ms after the last call: inside the 5 s gap → scheduled, not run now
  assert.equal(h.calls.length, 1);
  await h.advance(PRESENT_POLL_MIN_GAP_MS);
  assert.equal(h.calls.length, 2, 'the trailing call runs when the gap is over');
  await h.answer(['a']);
  await h.advance(PRESENT_POLL_INTERVAL_MS);
  assert.equal(h.calls.length, 3, 'and then once a minute');
});

test('poller: the answer of a call that finishes after stop() is ignored; a rejected call is a null result', async () => {
  const h = harness();
  h.poller.start();
  h.poller.stop();
  await h.answer(['late']);
  assert.deepEqual(h.results, [], 'ignored after stop');
  const h2 = harness();
  const failing = createPresentPoller({
    fetch: () => Promise.reject(new Error('network')), isForeground: () => true, onResult: (r) => h2.results.push(r), now: () => 0,
    setTimer: () => 1, clearTimer: () => undefined, setRepeat: () => 1, clearRepeat: () => undefined,
  });
  failing.start();
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(h2.results, [null]);
});

// ── static checks: migration, service, hook, screen ──────────────────────────────────────────────────────────
test('migration 243: security definer, stable, caller must be present, 100 ids, both-way blocks, read-only, grants', () => {
  const name = readdirSync(new URL('../../supabase/migrations_archive/', import.meta.url)).find((f) => /_venue_present_users\.sql$/.test(f));
  assert.ok(name, 'the migration file exists');
  const sql = readFileSync(new URL(`../../supabase/migrations_archive/${name}`, import.meta.url), 'utf8');
  const code = sql.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n');
  assert.match(code, /create or replace function public\.venue_present_users\(p_business_id uuid, p_user_ids uuid\[\]\)\s+returns uuid\[\]/);
  assert.match(code, /language plpgsql\s+stable\s+security definer\s+set search_path = public/);
  assert.match(code, /if v_uid is null or p_business_id is null or p_user_ids is null then\s+return '\{\}'::uuid\[\];/);
  assert.match(code, /if not public\.venue_presence_ok\(p_business_id, v_uid\) then\s+return '\{\}'::uuid\[\];/);
  assert.match(code, /unnest\(p_user_ids\[1:100\]\)/);
  assert.match(code, /select distinct x\.id/);
  assert.match(code, /where public\.venue_presence_ok\(p_business_id, c\.id\)/);
  assert.match(code, /\(b\.blocker_id = v_uid and b\.blocked_id = c\.id\) or \(b\.blocker_id = c\.id and b\.blocked_id = v_uid\)/);
  assert.match(code, /revoke all on function public\.venue_present_users\(uuid, uuid\[\]\) from public, anon;/);
  assert.match(code, /grant execute on function public\.venue_present_users\(uuid, uuid\[\]\) to authenticated;/);
  assert.deepEqual(code.match(/^grant .*$/gm), ['grant execute on function public.venue_present_users(uuid, uuid[]) to authenticated;'], 'the only grant is to authenticated');
  assert.doesNotMatch(code, /\b(insert|update|delete|drop|truncate)\b/i, 'read-only, no drop');
  // the check script and the rollback exist too
  assert.match(readFileSync(new URL('../../supabase/rollbacks/243_venue_present_users_rollback.sql', import.meta.url), 'utf8'), /drop function if exists public\.venue_present_users\(uuid, uuid\[\]\);/);
  assert.match(readFileSync(new URL('../../supabase/scripts/243_check.sql', import.meta.url), 'utf8'), /venue_present_users/);
});

test('poller: a change that arrives while a call is in flight asks again afterwards', async () => {
  const h = harness();
  h.poller.start();
  h.poller.trigger();
  await h.answer(['old']);
  await h.advance(PRESENT_POLL_MIN_GAP_MS);
  assert.equal(h.calls.length, 2);
});

test('service: room_present_users, null on any failure', () => {
  const svc = read('services/venuePresence.ts');
  assert.match(svc, /supabase\.rpc\('room_present_users' as never, \{ p_room: roomId \} as never\)/);
  assert.match(svc, /warnOnce\('room_present_users', error\);\s*return null;/);
  assert.doesNotMatch(svc, /venue_present_users/);
});

test('hook: a failed call keeps the last list; no calls unless enabled; foreground, 60 s and signal refresh', () => {
  const hook = read('hooks/useRoomPresence.ts');
  assert.match(hook, /onResult: \(people\) => \{ if \(people\) setAnswer\(\{ roomId, people \}\); \}/);
  assert.match(hook, /if \(!enabled \|\| !roomId\) \{\s*setAnswer\(null\);\s*return undefined;/);
  assert.match(hook, /if \(next === 'active'\) poller\.trigger\(\);/);
  assert.match(hook, /createSignalDebounce\(poller\.trigger/);
  assert.match(hook, /sub\.remove\(\);\s*debounce\.cancel\(\);\s*poller\.stop\(\);/);
  assert.equal(PRESENT_POLL_INTERVAL_MS, 60_000);
});

test('ChatRoomScreen: the avatar row and the count are the server list of the room on screen (the entry room for older servers)', () => {
  const room = read('screens/chat/ChatRoomScreen.tsx');
  assert.match(room, /useRoomPresence\(\{\s*roomId: activeRoomId,\s*anchorRoomId: rootRoomId,\s*enabled: isSupabaseConfigured && !entryVisible && !!user\?\.id,/);
  assert.match(room, /const usersInRoom = \(isSupabaseConfigured \? peopleWithOwner : DEMO_USERS\)\.filter\(/);
  assert.match(room, /const activeCount = usersInRoom\.length;/);
  assert.match(room, /onChange: presenceChanged,/);
});

// ── the owner sees themself (they have no geo-presence) ─────────────────────────────────────────────────────
const self = { id: 'owner', display_name: 'Olga', avatar_url: null };
const ana = { id: 'a', display_name: 'Ana', avatar_url: null };
const asOwner = { isOwner: true, incognito: false };

test('withOwnerSelf: the owner missing from the list goes first; an empty list becomes just the owner', () => {
  assert.deepEqual(withOwnerSelf([ana], self, asOwner), [self, ana]);
  assert.deepEqual(withOwnerSelf([], self, asOwner), [self]);
});

test('withOwnerSelf: untouched when already listed, incognito, not the owner, or without an id', () => {
  const listed = [ana, { ...self }];
  assert.equal(withOwnerSelf(listed, self, asOwner), listed);
  const people = [ana];
  assert.equal(withOwnerSelf(people, self, { isOwner: true, incognito: true }), people);
  assert.equal(withOwnerSelf(people, self, { isOwner: false, incognito: false }), people);
  assert.equal(withOwnerSelf(people, { ...self, id: undefined }, asOwner), people);
});

test('ChatRoomScreen: the owner is added only locally, with the incognito and owner flags', () => {
  const room = read('screens/chat/ChatRoomScreen.tsx');
  assert.match(room, /withOwnerSelf\(\s*people,/);
  assert.match(room, /\{ isOwner, incognito: !!enteredIncognito\?\.enabled \}/);
});
