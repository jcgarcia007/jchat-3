// E4 · nombre por local (migración 301): las reglas puras de la app y la caché de nombres.
// Run from mobile/:  node --test scripts/venue-names.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'venue-names-'));
const opts = { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } };
for (const name of ['venueNames', 'messageProfiles']) {
  writeFileSync(join(dir, `${name}.mjs`), ts.transpileModule(read(`utils/${name}.ts`), opts).outputText.replace(/from '(\.\/[^']+)'/g, "from '$1.mjs'"));
}
const load = (name) => import(pathToFileURL(join(dir, `${name}.mjs`)).href);
const V = await load('venueNames');
const P = await load('messageProfiles');

const identity = (over = {}) => ({ mode: 'name', nickname: null, display_name: 'Ana López', username: 'ana', chosen: false, legacy_hidden: false, clash: false, minutes_left: 0, ...over });

test('the server answer is read strictly; anything else means «this server does not have it»', () => {
  assert.deepEqual(V.parseVenueIdentity(identity()), { mode: 'name', nickname: null, displayName: 'Ana López', username: 'ana', chosen: false, legacyHidden: false, clash: false, minutesLeft: 0 });
  for (const bad of [null, undefined, 'x', [], {}, identity({ mode: 'other' })]) assert.equal(V.parseVenueIdentity(bad), null);
});

test('the sheet preselects the choice; the old «hide my name» preselects the nickname, empty', () => {
  const p = (o) => V.parseVenueIdentity(identity(o));
  assert.equal(V.initialMode(p()), 'name');
  assert.equal(V.initialMode(p({ chosen: true, mode: 'username' })), 'username');
  assert.equal(V.initialMode(p({ legacy_hidden: true, display_name: null })), 'nickname');
  assert.equal(V.initialMode(p({ legacy_hidden: true, chosen: true, mode: 'name' })), 'name');
});

test('the row shows the effective name; null means «only your photo»', () => {
  const p = (o) => V.parseVenueIdentity(identity(o));
  assert.equal(V.rowName(p({ chosen: true, mode: 'nickname', nickname: 'Zorro', display_name: 'Zorro' })), 'Zorro');
  assert.equal(V.rowName(p({ display_name: null })), '@ana');
  assert.equal(V.rowName(p({ legacy_hidden: true, display_name: null })), null);
});

test('server errors: which message, and how many minutes are left', () => {
  assert.deepEqual(V.identityError({ message: 'nickname_taken' }), { kind: 'taken' });
  assert.deepEqual(V.identityError({ message: 'nickname_not_allowed' }), { kind: 'not_allowed' });
  assert.deepEqual(V.identityError({ message: 'nickname_empty' }), { kind: 'empty' });
  assert.deepEqual(V.identityError({ message: 'nickname_too_soon', details: '7' }), { kind: 'too_soon', minutes: 7 });
  assert.deepEqual(V.identityError({ message: 'nickname_too_soon', details: null }), { kind: 'too_soon', minutes: 10 });
  assert.deepEqual(V.identityError({ message: 'Network request failed' }), { kind: 'unknown' });
  assert.deepEqual(V.identityError(null), { kind: 'unknown' });
});

test('the nickname field counts characters as the server does and never takes line breaks', () => {
  assert.equal(V.nicknameLength('Ana 🔥'), 5);
  assert.equal(V.limitNickname('a'.repeat(30)), 'a'.repeat(20));
  assert.equal(V.limitNickname('🔥'.repeat(25)), '🔥'.repeat(20));
  assert.equal(V.limitNickname('Ana\nB\r'), 'AnaB');
});

test('the @ is shown beside a nickname only, and only when the server sent it (owner, staff, yourself)', () => {
  assert.equal(V.handleFor({ mode: 'nickname', username: 'ana' }), '@ana');
  assert.equal(V.handleFor({ mode: 'nickname', username: null }), null);
  assert.equal(V.handleFor({ mode: 'name', username: 'ana' }), null);
  assert.equal(V.handleFor({ mode: 'username', username: 'ana' }), null);
});

test('a second line with the @ is not repeated when the name already is the @', () => {
  assert.equal(V.secondLine('Ana López', 'ana'), '@ana');
  assert.equal(V.secondLine('@ana', 'ana'), null);
  assert.equal(V.secondLine('Zorro', null), null);
  assert.equal(V.secondLine(null, 'ana'), null);
});

test('profiles of a venue: the venue name, never the real one for somebody the server did not return', () => {
  const pub = [{ id: 'a', display_name: 'Real A', username: 'ra', avatar_url: 'u/a' }, { id: 'b', display_name: null, username: 'rb', avatar_url: null }];
  assert.deepEqual(V.mergeProfiles(['a', 'b'], pub, [{ id: 'a', display_name: 'Zorro', username: null, mode: 'nickname' }]), [
    { id: 'a', name: 'Zorro', avatar: 'u/a', handle: null },
    { id: 'b', name: null, avatar: null, handle: null },
  ]);
  assert.equal(V.mergeProfiles(['a'], pub, [{ id: 'a', display_name: 'Zorro', username: 'ra', mode: 'nickname' }])[0].handle, '@ra');
  // a server without migration 301 (null): exactly what the app painted before
  assert.deepEqual(V.mergeProfiles(['a', 'b'], pub, null), [
    { id: 'a', name: 'Real A', avatar: 'u/a', handle: null },
    { id: 'b', name: 'rb', avatar: null, handle: null },
  ]);
});

test('cache: reload brings the new name of somebody already known and says who changed', async () => {
  let name = 'Zorro';
  const cache = P.createProfileCache(async (ids) => ids.map((id) => ({ id, name, avatar: null, handle: '@ana' })));
  await cache.ensure(['a']);
  assert.equal(cache.names.get('a'), 'Zorro');
  assert.equal(cache.handles.get('a'), '@ana');
  assert.deepEqual(await cache.reload(['a']), []);
  name = 'Lince';
  assert.deepEqual(await cache.reload(['a']), ['a']);
  assert.equal(cache.apply({ id: 'm', user_id: 'a', sender_name: 'Zorro' }).sender_name, 'Lince');
});

test('cache: a name the server stops giving is not kept, and a failed reload keeps what there was', async () => {
  let rows = [{ id: 'a', name: 'Zorro', avatar: null }];
  let fail = false;
  const cache = P.createProfileCache(async () => { if (fail) throw new Error('offline'); return rows; });
  await cache.ensure(['a']);
  fail = true;
  assert.deepEqual(await cache.reload(['a']), []);
  assert.equal(cache.names.get('a'), 'Zorro');
  fail = false; rows = [{ id: 'a', name: null, avatar: null }];
  assert.deepEqual(await cache.reload(['a']), ['a']);
  assert.equal(cache.names.has('a'), false);
});

test('which present people need their name asked again: unknown ones and those whose list name differs', () => {
  const names = new Map([['a', 'Zorro'], ['b', 'Bea']]);
  const people = [
    { id: 'a', display_name: 'Lince' }, { id: 'b', display_name: 'Bea' }, { id: 'c', display_name: 'Cris' },
    { id: 'd', display_name: 'fallback', name_hidden: true },
  ];
  assert.deepEqual(V.staleNames(people, (id) => names.get(id), (id) => names.has(id)), ['a', 'c']);
});

// ── Source guards ────────────────────────────────────────────────────────────
// A screen or service used inside a venue that reads other people's profiles must go through the venue names;
// reading public_profiles alone would show the real name or @ there.
test('no leak: whatever reads profiles inside a venue also uses the venue names', async () => {
  const { readdirSync, readFileSync } = await import('node:fs');
  const root = new URL('../', import.meta.url);
  const dirs = ['components/chat', 'components/match', 'components/games', 'screens/chat', 'screens/match'];
  const files = [
    ...dirs.flatMap((dir) => readdirSync(new URL(`${dir}/`, root)).filter((n) => /\.tsx?$/.test(n)).map((n) => `${dir}/${n}`)),
    'services/matchChat.ts',
    'hooks/useMatchNotificationLabels.ts',
  ];
  const leaking = files.filter((file) => {
    const source = readFileSync(new URL(file, root), 'utf8');
    return source.includes("from('public_profiles')") && !/\/venueNames['"]|venueNameOverrides/.test(source);
  });
  assert.deepEqual(leaking, []);
});

test('the keyboard return key saves the text it carries, not the text of the previous render', async () => {
  const { readFileSync } = await import('node:fs');
  const source = readFileSync(new URL('../components/chat/VenueNameSheet.tsx', import.meta.url), 'utf8');
  assert.match(source, /onSubmitEditing=\{\(event\) => void done\(limitNickname\(event\.nativeEvent\.text\)\)\}/);
});
