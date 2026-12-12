// "Personas en el local" (R-2b): the parser of room_present_people, the open/close rules, the two privacy switches and their preview, the
// table-seat retry schedule, and that nothing in the new UI writes a colour by hand or leaks a person on a public channel.
// Run from mobile/:  node --test scripts/people-gallery.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'people-gallery-'));
const opts = { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } };
for (const name of ['roomPresence', 'peopleGallery', 'tableSeat']) writeFileSync(join(dir, `${name}.mjs`), ts.transpileModule(read(`utils/${name}.ts`), opts).outputText);
const load = (name) => import(pathToFileURL(join(dir, `${name}.mjs`)).href);
const { parsePresentRows, isMissingFunctionError } = await load('roomPresence');
const G = await load('peopleGallery');
const { nextTableSeatDelayMs, TABLE_SEAT_RETRY_DELAYS_MS } = await load('tableSeat');

const code = (p) => read(p).replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');

// ── parser ─────────────────────────────────────────────────────────────────────────────────────────────────────
test('room_present_people rows: name, photo, table; nulls and blanks fall back to the generic name and mark the name hidden', () => {
  const rows = [
    { id: 'a', username: 'ana', display_name: 'Ana', avatar_url: 'https://x/a.jpg', table_label: 'VIP' },
    { id: 'b', username: null, display_name: null, avatar_url: null, table_label: null },
    { id: 'c', username: '', display_name: '   ', avatar_url: '', table_label: '  ' },
    { id: 'd', username: 'dani', display_name: null, avatar_url: null },
    { id: 'a', username: 'dup', display_name: 'Dup' },
  ];
  const people = parsePresentRows(rows, 'Usuario');
  assert.equal(people.length, 4);
  assert.deepEqual(people[0], { id: 'a', display_name: 'Ana', avatar_url: 'https://x/a.jpg', name_hidden: false, table_label: 'VIP' });
  assert.deepEqual(people[1], { id: 'b', display_name: 'Usuario', avatar_url: null, name_hidden: true, table_label: null });
  assert.equal(people[2].name_hidden, true);
  assert.equal(people[2].table_label, null);
  assert.equal(people[3].display_name, 'dani');
  assert.equal(people[3].name_hidden, false);
});

test('old rows (room_present_users, no table_label column) still parse; a non-list keeps the previous answer', () => {
  const people = parsePresentRows([{ id: 'x', username: 'x', display_name: 'X', avatar_url: null }], 'Usuario');
  assert.equal(people[0].table_label, null);
  assert.equal(parsePresentRows(null, 'Usuario'), null);
  assert.equal(parsePresentRows({}, 'Usuario'), null);
});

test('a function that is not on the server is recognised (so the app falls back to room_present_users), other errors are not', () => {
  assert.ok(isMissingFunctionError({ code: 'PGRST202', message: 'Could not find the function public.room_present_people(p_room) in the schema cache' }));
  assert.ok(isMissingFunctionError({ code: '42883', message: 'function public.room_present_people(uuid) does not exist' }));
  assert.ok(!isMissingFunctionError({ code: '42501', message: 'permission denied for function room_present_people' }));
  assert.ok(!isMissingFunctionError({ code: 'PGRST301', message: 'JWT expired' }));
  assert.ok(!isMissingFunctionError(null));
});

// ── open / close ──────────────────────────────────────────────────────────────────────────────────────────────
test('the panel opens with the button, closes with every other way out, and never opens with the keyboard up', () => {
  assert.equal(G.nextGalleryOpen(false, 'toggle'), true);
  assert.equal(G.nextGalleryOpen(true, 'toggle'), false);
  assert.equal(G.nextGalleryOpen(false, 'open'), true);
  assert.equal(G.nextGalleryOpen(false, 'toggle', true), false);
  assert.equal(G.nextGalleryOpen(false, 'open', true), false);
  for (const event of ['close', 'outside', 'escape', 'room-changed', 'keyboard-opened', 'left-venue']) {
    assert.equal(G.nextGalleryOpen(true, event), false, event);
    assert.equal(G.nextGalleryOpen(false, event), false, event);
  }
});

// ── privacy switches ──────────────────────────────────────────────────────────────────────────────────────────
test('defaults by absence of key: name visible, table hidden; same rule as the server', () => {
  for (const raw of [undefined, null, {}, [], 'x', 7, { whoCanDMMe: 'everyone' }]) assert.deepEqual(G.galleryPrefsFrom(raw), { showName: true, showTable: false }, JSON.stringify(raw));
  assert.deepEqual(G.galleryPrefsFrom({ showNameInVenueGallery: false, showTableInVenueGallery: true }), { showName: false, showTable: true });
  assert.deepEqual(G.galleryPrefsFrom({ showNameInVenueGallery: 'false', showTableInVenueGallery: 'true' }), { showName: true, showTable: false }); // only real booleans count
  assert.equal(G.GALLERY_NAME_KEY, 'showNameInVenueGallery');
  assert.equal(G.GALLERY_TABLE_KEY, 'showTableInVenueGallery');
});

test('the "así te ven" preview follows the switches', () => {
  const me = { displayName: ' Ana ', tableLabel: 'VIP' };
  assert.deepEqual(G.galleryPreview({ showName: true, showTable: false }, me), { name: 'Ana', table: null });
  assert.deepEqual(G.galleryPreview({ showName: false, showTable: true }, me), { name: null, table: 'VIP' });
  assert.deepEqual(G.galleryPreview({ showName: false, showTable: false }, me), { name: null, table: null });
  assert.deepEqual(G.galleryPreview({ showName: true, showTable: true }, { displayName: '', tableLabel: '  ' }), { name: null, table: null });
});

test('a card draws no name line when the name is hidden, and shows the table only when it arrives', () => {
  assert.deepEqual(G.galleryCardText({ display_name: 'Usuario', name_hidden: true, table_label: 'Bar' }, false), { name: null, table: 'Bar', isMe: false });
  assert.deepEqual(G.galleryCardText({ display_name: 'Ana', name_hidden: false, table_label: null }, true), { name: 'Ana', table: null, isMe: true });
  assert.equal(G.galleryCardWidth(300, 12, 10), 133);
  assert.equal(G.galleryCardWidth(0, 12, 10), 0);
  assert.equal(G.GALLERY_SERVER_LIMIT, 200);
});

// ── table seat retries ────────────────────────────────────────────────────────────────────────────────────────
test('the table is retried a few times with growing delays and then given up until the next scan', () => {
  assert.deepEqual([...TABLE_SEAT_RETRY_DELAYS_MS], [3000, 10000, 30000, 90000, 240000]);
  assert.equal(nextTableSeatDelayMs(0), 3000);
  assert.equal(nextTableSeatDelayMs(4), 240000);
  assert.equal(nextTableSeatDelayMs(5), null);
  assert.equal(nextTableSeatDelayMs(-1), null);
});

// ── wiring and hygiene ────────────────────────────────────────────────────────────────────────────────────────
test('no colour is written by hand in the new components (tokens only)', () => {
  for (const file of ['components/chat/PeopleGalleryPanel.tsx', 'components/chat/PeopleGalleryCard.tsx']) {
    const src = code(file);
    assert.doesNotMatch(src, /#[0-9a-fA-F]{3,8}\b/, file);
    assert.doesNotMatch(src, /rgba?\(/, file);
  }
});

test('blur only on iOS and web; reduce transparency gives a solid panel; Escape closes on web', () => {
  const panel = code('components/chat/PeopleGalleryPanel.tsx');
  assert.match(panel, /const blur = Platform\.OS === 'ios' \|\| Platform\.OS === 'web';/);
  assert.match(panel, /blur && !reduceTransparency/);
  assert.match(panel, /reduceTransparency \? c\.bgSurface : c\.galleryScrim/);
  assert.match(panel, /event\.key === 'Escape'/);
  assert.match(panel, /accessibilityViewIsModal/);
  assert.match(panel, /hardwareBackPress/); // Android Back closes the panel first
});

test('the screen closes the panel on room change and keyboard, hides the chat from screen readers while open, and reuses handleUserPress', () => {
  const screen = code('screens/chat/ChatRoomScreen.tsx');
  assert.match(screen, /nextGalleryOpen\(open, 'room-changed'\)\); \}, \[activeRoomId\]\)/);
  assert.match(screen, /nextGalleryOpen\(open, 'keyboard-opened'\)/);
  assert.match(screen, /importantForAccessibility=\{galleryOpen \? 'no-hide-descendants' : 'auto'\}/);
  assert.match(screen, /onPressPerson=\{handleUserPress\}/);
  assert.match(screen, /people=\{usersInRoom\}/); // the same list as the row, after blocks are applied
});

test('the row of photos keeps its behaviour: same avatars, the grid button is extra and has a 44 pt target', () => {
  const bar = code('components/chat/ChatTopBar.tsx');
  assert.match(bar, /usersInRoom\.map\(\(u\) => \(\s*<UserAvatar/);
  assert.match(bar, /testID="people-gallery-button"/);
  assert.match(bar, /galleryBtn: \{\s*width: 44,\s*height: 44,/);
  assert.match(bar, /accessibilityState=\{\{ expanded: galleryOpen \}\}/);
});

test('privacy: the two switches exist with the right defaults and the "así te ven" preview', () => {
  const screen = code('screens/settings/PrivacyScreen.tsx');
  assert.match(screen, /showNameInVenueGallery: true,\s*showTableInVenueGallery: false,/);
  assert.match(screen, /setting-showNameInVenueGallery/);
  assert.match(screen, /setting-showTableInVenueGallery/);
  assert.match(screen, /venue-gallery-preview/);
  assert.match(screen, /galleryPrefsFrom\(raw\)\.showName/);
});

test('the table is saved from the QR entry and forgotten when the venue session ends; the presence channels still carry no identities', () => {
  assert.match(code('navigation/AppNavigator.tsx'), /claimMyTable\(entry\.tableQrToken\)/);
  assert.match(code('context/VenueSessionContext.tsx'), /releaseMyTable\(current\.businessId\)/);
  assert.match(code('services/venuePresence.ts'), /rpc\('set_my_table' as never, \{ p_token: token \}/);
  assert.match(code('services/venuePresence.ts'), /rpc\('room_present_people' as never/);
  const hook = code('screens/chat/usePresenceChannels.ts');
  assert.doesNotMatch(hook, /user_?id|userId|display_?name|username|avatar|table_label/i);
});

test('i18n: every new string exists in es and en', () => {
  for (const [file, group] of [['chat.json', 'peopleGallery'], ['settings.json', 'privacy']]) {
    const en = JSON.parse(read(`i18n/locales/en/${file}`))[group];
    const es = JSON.parse(read(`i18n/locales/es/${file}`))[group];
    const keys = group === 'peopleGallery' ? Object.keys(en) : ['sectionVenue', 'venueShowName', 'venueShowNameSub', 'venueShowTable', 'venueShowTableSub', 'venuePreviewTitle', 'venuePreviewNoName', 'venuePreviewTable', 'venuePreviewTableLine'];
    for (const key of keys) {
      assert.ok(typeof en[key] === 'string' && en[key].length > 0, `en ${file} ${key}`);
      assert.ok(typeof es[key] === 'string' && es[key].length > 0, `es ${file} ${key}`);
    }
  }
});
