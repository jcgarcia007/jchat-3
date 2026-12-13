// E2 «Mostrar mi mesa» y E3 «En esta mesa» / «De paso» (298 y 299): las reglas puras de la app.
// Run from mobile/:  node --test scripts/table-visibility.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'table-visibility-'));
const opts = { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } };
for (const name of ['roomPresence', 'tableVisibility', 'tableRoomPeople']) {
  writeFileSync(join(dir, `${name}.mjs`), ts.transpileModule(read(`utils/${name}.ts`), opts).outputText.replace(/from '(\.\/[^']+)'/g, "from '$1.mjs'"));
}
const load = (name) => import(pathToFileURL(join(dir, `${name}.mjs`)).href);
const V = await load('tableVisibility');
const R = await load('tableRoomPeople');

// ── E2: el estado que dice el servidor ────────────────────────────────────────────────────────────────────────
test('the server state is read strictly; anything else means «this server does not have it»', () => {
  assert.deepEqual(V.parseTableVisibility({ visible: true, choice: null, disclosed: true }), { visible: true, choice: null, disclosed: true });
  assert.deepEqual(V.parseTableVisibility({ visible: false, choice: 'off', disclosed: false }), { visible: false, choice: 'off', disclosed: false });
  assert.equal(V.parseTableVisibility({ visible: false, choice: 'maybe', disclosed: true }).choice, null);
  for (const bad of [null, undefined, 'x', [], {}, { visible: 'true', disclosed: true }]) assert.equal(V.parseTableVisibility(bad), null);
});

test('the sheet switch starts ON unless the person chose off', () => {
  assert.equal(V.sheetTableOn({ visible: false, choice: null, disclosed: false }), true);
  assert.equal(V.sheetTableOn({ visible: true, choice: 'on', disclosed: true }), true);
  assert.equal(V.sheetTableOn({ visible: false, choice: 'off', disclosed: true }), false);
});

test('entering saves «seen»; the choice only if the person touched the switch; the app never sends a date', () => {
  assert.deepEqual(V.disclosurePatch(null), { tableDisclosureSeenAt: true });
  assert.deepEqual(V.disclosurePatch(false), { tableDisclosureSeenAt: true, tableVisibility: 'off' });
  assert.deepEqual(V.disclosurePatch(true), { tableDisclosureSeenAt: true, tableVisibility: 'on' });
});

test('the one-time sheet: only with a table, already inside, never seen, no choice yet, and not staff', () => {
  const state = { visible: false, choice: null, disclosed: false };
  const base = { tableLabel: 'Mesa 4', entered: true, state, staff: false };
  assert.equal(V.needsTableNotice(base), true);
  assert.equal(V.needsTableNotice({ ...base, tableLabel: undefined }), false);
  assert.equal(V.needsTableNotice({ ...base, entered: false }), false);
  assert.equal(V.needsTableNotice({ ...base, staff: true }), false);
  assert.equal(V.needsTableNotice({ ...base, staff: null }), false, 'unknown: wait, never show it to staff by mistake');
  assert.equal(V.needsTableNotice({ ...base, state: null }), false, 'server without 298');
  assert.equal(V.needsTableNotice({ ...base, state: { ...state, disclosed: true } }), false);
  assert.equal(V.needsTableNotice({ ...base, state: { ...state, choice: 'off' } }), false);
});

// ── E3: la lista de un subchat de mesa ────────────────────────────────────────────────────────────────────────
test('room_people_tables rows: the same person fields plus the group', () => {
  const rows = [
    { id: 'a', username: 'ana', display_name: 'Ana', avatar_url: null, table_label: 'Mesa 1', relation: 'anchored' },
    { id: 'c', username: null, display_name: null, avatar_url: null, table_label: null, relation: 'visiting' },
    { id: 'p', username: 'pe', display_name: 'Pe', avatar_url: null, table_label: null, relation: 'present' },
    { id: 'z', username: 'zz', display_name: 'Z', relation: 'whatever' },
  ];
  const people = R.parseTableRoomRows(rows, 'Usuario');
  assert.equal(R.parseTableRoomRows('not a list', 'Usuario'), null, 'keep the last list');
  assert.deepEqual(people.map((p) => [p.id, p.relation, p.display_name]), [['a', 'anchored', 'Ana'], ['c', 'visiting', 'Usuario'], ['p', 'present', 'Pe'], ['z', 'present', 'Z']]);
  assert.equal(people[0].table_label, 'Mesa 1');
});

test('two groups only in a table room; elsewhere there are no sections', () => {
  const p = (id, relation) => ({ id, display_name: id, avatar_url: null, relation });
  assert.equal(R.tableSections([p('a', 'present'), p('b', 'present')]), null);
  assert.equal(R.tableSections([p('a', undefined)]), null, 'the old list has no relation');
  assert.equal(R.tableSections([]), null);
  const s = R.tableSections([p('v', 'visiting'), p('a', 'anchored')]);
  assert.deepEqual([s.anchored.map((x) => x.id), s.visiting.map((x) => x.id)], [['a'], ['v']]);
  assert.deepEqual(R.tableSections([p('v', 'visiting')]).anchored, [], 'an empty «at this table» is still a section');
});

// ── E3: el latido ─────────────────────────────────────────────────────────────────────────────────────────────
function fakeBeat() {
  const calls = [];
  let tick = null;
  let cleared = 0;
  const beat = R.createRoomViewBeat({
    touch: (room) => calls.push(`touch ${room}`),
    clear: () => calls.push('clear'),
    setRepeat: (fn, ms) => { tick = { fn, ms }; return tick; },
    clearRepeat: (handle) => { cleared += 1; if (handle === tick) tick = null; },
  });
  return { beat, calls, get tick() { return tick; }, get cleared() { return cleared; } };
}

test('the beat: touches when a room opens and every 60 s, replaces on change, clears when nothing is on screen', () => {
  const f = fakeBeat();
  f.beat.update('r1');
  assert.deepEqual(f.calls, ['touch r1']);
  assert.equal(f.tick.ms, 60_000);
  f.tick.fn();
  f.beat.update('r1');
  assert.deepEqual(f.calls, ['touch r1', 'touch r1'], 'the same room does not restart it');
  f.beat.update('r2');
  assert.deepEqual(f.calls.slice(2), ['touch r2'], 'one row per person: no clear needed between rooms');
  f.beat.update(null);
  assert.deepEqual(f.calls.slice(3), ['clear']);
  assert.equal(f.tick, null);
  f.beat.update(null);
  assert.equal(f.calls.length, 4, 'clearing twice calls once');
});

test('the beat without a session: stops and calls nothing', () => {
  const f = fakeBeat();
  f.beat.update('r1');
  f.beat.drop();
  assert.deepEqual(f.calls, ['touch r1']);
  assert.equal(f.tick, null);
  f.beat.update(null);
  assert.deepEqual(f.calls, ['touch r1']);
});

test('the gallery of a table room: a header per group, two cards per row, and the empty line only for «at this table»', () => {
  const p = (id) => ({ id });
  const rows = R.sectionRows({ anchored: [p('a'), p('b'), p('c')], visiting: [p('v')] });
  assert.deepEqual(rows.map((r) => (r.kind === 'cards' ? `cards:${r.people.map((x) => x.id).join('')}` : r.kind === 'header' ? `header:${r.group}:${r.count}` : r.kind)), ['header:anchored:3', 'cards:ab', 'cards:c', 'header:visiting:1', 'cards:v']);
  assert.deepEqual(R.sectionRows({ anchored: [], visiting: [p('v')] }).map((r) => r.kind), ['header', 'empty', 'header', 'cards']);
  assert.deepEqual(R.sectionRows({ anchored: [p('a')], visiting: [] }).map((r) => r.kind), ['header', 'cards'], 'an empty «visiting» is not drawn');
});

// ── E2: la clave vieja no puede volver a encender la mesa con una copia antigua ────────────────────────────────
test('saving the whole privacy object carries what the server says about the table, never a stale copy', () => {
  const stale = { showTableInVenueGallery: true, showNameInVenueGallery: false };
  assert.deepEqual(V.withTableState(stale, { visible: false, choice: 'off', disclosed: true }), { showTableInVenueGallery: false, showNameInVenueGallery: false });
  assert.deepEqual(V.withTableState({ showTableInVenueGallery: false }, { visible: true, choice: null, disclosed: true }), { showTableInVenueGallery: true });
  assert.equal(V.withTableState(stale, null), stale, 'a server without 298: the object goes as before');
  const screen = read('screens/settings/PrivacyScreen.tsx');
  assert.match(screen, /privacy_settings: withTableState\(next, tableStateRef\.current\)/);
});

// ── Fallos de guardado, copias antiguas y el botón Atrás: nunca se enseña una mesa que la persona no quiso enseñar ──
test('turning the table off while others can see it must be saved first', () => {
  const visible = { visible: true, choice: null, disclosed: true };
  assert.equal(V.hidesTableNow(false, visible), true);
  assert.equal(V.hidesTableNow(true, visible), false);
  assert.equal(V.hidesTableNow(null, visible), false, 'switch not touched');
  assert.equal(V.hidesTableNow(false, { visible: false, choice: null, disclosed: false }), false, 'already hidden: a failed save shows nothing');
  assert.equal(V.hidesTableNow(false, null), false);
  const chat = read('screens/chat/ChatRoomScreen.tsx');
  assert.match(chat, /if \(hidingTable && !\(await acknowledgeTable\(\)\)\) \{[\s\S]*?return;[\s\S]*?geoGate\.checkAndEnter\(\)[\s\S]*?if \(!hidingTable\) await acknowledgeTable\(\)/);
  assert.match(read('hooks/useTableVisibility.ts'), /if \(!hiding\) setClosedKey\(key\);/);
});

test('a failed refresh in Privacy keeps what the server last said, and the old key follows the switch', () => {
  const off = { visible: false, choice: 'off', disclosed: true };
  assert.equal(V.keepTableState(off, null), off);
  assert.equal(V.keepTableState(null, off), off);
  assert.equal(V.keepTableState(null, null), null, 'a server without 298');
  const screen = read('screens/settings/PrivacyScreen.tsx');
  assert.match(screen, /setTableState\(\(previous\) => keepTableState\(previous, state\)\)/);
  assert.match(screen, /setSettings\(\(current\) => \(\{ \.\.\.current, showTableInVenueGallery: value \}\)\)/);
});

test('the Back button of the one-time sheet closes it without accepting the notice', () => {
  const sheet = read('components/chat/TableNoticeSheet.tsx');
  assert.match(sheet, /onRequestClose=\{onDismiss\}/);
  assert.doesNotMatch(sheet, /onRequestClose=\{onDone\}/);
  const hook = read('hooks/useTableVisibility.ts');
  assert.match(hook, /const dismiss = useCallback\(/);
});
