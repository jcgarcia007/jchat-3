// E5 — the entry sheet is shown every time the venue is entered from OUTSIDE the chat, never on the way back to it.
// Run from mobile/:  node --test scripts/entry-sheet.test.mjs
//
// The intent travels in the route: an outside entry sends a fresh `entryNonce`, a return does not. The screen consumes it once.
import assert from 'node:assert/strict';
import { mkdtempSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { CommonActions, StackActions, StackRouter } from '@react-navigation/routers';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'entry-sheet-'));
async function load(name) {
  writeFileSync(
    join(dir, `${name}.mjs`),
    ts.transpileModule(readFileSync(new URL(`../utils/${name}.ts`, import.meta.url), 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 },
    }).outputText,
  );
  return import(pathToFileURL(join(dir, `${name}.mjs`)).href);
}
const S = await load('entrySheet');
const { planVenueChatNavigation } = await load('venueChatNav');

const src = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('a new nonce every time', () => {
  const all = new Set(Array.from({ length: 50 }, () => S.newEntryNonce()));
  assert.equal(all.size, 50);
});

test('mount: no session of this venue → the sheet as before, from outside or on the way back', () => {
  for (const entryNonce of ['n1', undefined]) {
    assert.equal(S.sheetOnMount({ sessionRoomId: null, roomId: 'r1', entryNonce }), 'first');
    assert.equal(S.sheetOnMount({ sessionRoomId: 'other', roomId: 'r1', entryNonce }), 'first');
  }
});

test('mount with the session open: from outside → the sheet; on the way back → straight to the chat', () => {
  assert.equal(S.sheetOnMount({ sessionRoomId: 'r1', roomId: 'r1', entryNonce: 'n1' }), 'again');
  assert.equal(S.sheetOnMount({ sessionRoomId: 'r1', roomId: 'r1', entryNonce: undefined }), 'closed');
});

test('chat already mounted: a new nonce raises the sheet over it; no nonce changes nothing', () => {
  assert.equal(S.sheetOnNonce('closed', 'n2'), 'over');
  assert.equal(S.sheetOnNonce('closed', undefined), 'closed'); // consumed: re-render, back, rotation, foreground
  assert.equal(S.sheetOnNonce('first', 'n2'), 'first');
  assert.equal(S.sheetOnNonce('again', 'n2'), 'again');
  assert.equal(S.sheetOnNonce('over', 'n3'), 'over');
});

test('consumed once: after Enter nothing brings the sheet back until another outside entry', () => {
  let sheet = S.sheetOnMount({ sessionRoomId: 'r1', roomId: 'r1', entryNonce: 'n1' });
  sheet = 'closed'; // Enter
  sheet = S.sheetOnNonce(sheet, undefined); // the param was removed from the route
  assert.equal(sheet, 'closed');
  assert.equal(S.sheetOnNonce(sheet, 'n2'), 'over');
});

test('cancel: over the chat I was in → back to that chat; otherwise → where I came from', () => {
  assert.equal(S.cancelClosesSheetOnly('over'), true);
  assert.equal(S.cancelClosesSheetOnly('again'), false);
  assert.equal(S.cancelClosesSheetOnly('first'), false);
});

test('openVenueChat: the nonce travels in all three plans, and only when given', () => {
  const chat = (id) => [{ name: 'Tabs' }, { name: 'ChatRoom', params: { id } }];
  assert.deepEqual(planVenueChatNavigation([{ name: 'Tabs' }], 'a', undefined, 'n').params, { id: 'a', entryNonce: 'n' });
  assert.deepEqual(planVenueChatNavigation(chat('a'), 'a', '4', 'n').params, { id: 'a', tableLabel: '4', entryNonce: 'n' });
  assert.deepEqual(planVenueChatNavigation(chat('b'), 'a', undefined, 'n').params, { id: 'a', entryNonce: 'n' });
  assert.deepEqual(planVenueChatNavigation(chat('a'), 'a').params, { id: 'a' });
});

test('real router: a link to the room already open updates the SAME mounted chat with the nonce', () => {
  const options = { routeNames: ['Tabs', 'ChatRoom', 'DMs'], routeParamList: {}, routeGetIdList: {} };
  const router = StackRouter({});
  let state = router.getStateForAction(router.getInitialState(options), CommonActions.navigate('ChatRoom', { id: 'a' }), options);
  const key = state.routes[1].key;
  state = router.getStateForAction(state, StackActions.popTo('ChatRoom', { id: 'a', entryNonce: 'n' }), options);
  assert.equal(state.routes[1].key, key);
  assert.equal(state.routes[1].params.entryNonce, 'n');
});

// ── Every origin, one by one ──────────────────────────────────────────────────
// [file, calls that open the chat FROM OUTSIDE, calls that RETURN to it]
const ORIGINS = [
  ['screens/nearby/NearbyScreen.tsx', 1, 0],
  ['screens/map/MapScreen.tsx', 1, 0],
  ['components/map/BusinessCardSheet.tsx', 1, 0],
  ['components/reservations/NextReservationCard.tsx', 1, 0],
  ['screens/match/MatchMyProfileScreen.tsx', 0, 1],
  ['screens/checkout/PaymentSuccessScreen.tsx', 0, 1],
  ['screens/orders/OrderTrackingScreen.tsx', 0, 1],
];
/** The text of each `navigate(… 'ChatRoom' …)` call, up to its closing `);`. */
const chatCalls = (code) => [...code.matchAll(/navigate\(\s*'ChatRoom'[\s\S]*?\);/g)].map((m) => m[0]);

for (const [file, outside, back] of ORIGINS) {
  test(`origin ${file}`, () => {
    const calls = chatCalls(src(file));
    assert.equal(calls.filter((c) => c.includes('entryNonce: newEntryNonce()')).length, outside, 'outside entries');
    assert.equal(calls.filter((c) => !c.includes('entryNonce')).length, back, 'returns');
  });
}

test('no other screen or component opens the chat without being classified here', () => {
  const root = fileURLToPath(new URL('..', import.meta.url));
  const found = [];
  const walk = (folder) => {
    for (const name of readdirSync(join(root, folder))) {
      const path = `${folder}/${name}`;
      if (statSync(join(root, path)).isDirectory()) walk(path);
      else if (/\.tsx?$/.test(name) && chatCalls(src(path)).length) found.push(path);
    }
  };
  ['screens', 'components', 'context', 'hooks', 'services', 'utils'].forEach(walk);
  assert.deepEqual(found.sort(), ORIGINS.map(([f]) => f).sort());
});

test('links and QR are outside entries; the "Volver al chat" bar and notifications are returns', () => {
  const nav = src('navigation/AppNavigator.tsx');
  assert.match(nav, /const nonce = newEntryNonce\(\);/);
  assert.match(nav, /openVenueChat\(entry\.roomId, entry\.tableLabel \?\? undefined, nonce\)/);
  assert.match(nav, /route\.screen === 'ChatRoom'\) openVenueChat\(route\.params\.id\);/);
  assert.match(src('components/venue/VenueDock.tsx'), /onOpenChat\(session\.roomId\)/);
});

test('the screen: consumes the param and keeps the session untouched while the sheet is up', () => {
  const code = src('screens/chat/ChatRoomScreen.tsx');
  assert.match(code, /setParams\(\{ entryNonce: undefined \}\)/);
  assert.match(code, /if \(sheetOpen \|\| sessionRoomId !== rootRoomId\) return;\s*setChatMounted\(true\)/);
  assert.match(code, /if \(!sheetOpen && sessionRoomId === rootRoomId\) setMatchActive\(matchActive\)/);
  assert.match(code, /if \(!sheetOpen && enteredTableLabel && sessionBusinessId/);
});

test('E6: the three lines are pinned above Enter up to large text; with very large text or a tiny screen they scroll, first', () => {
  for (const scale of [1, 1.12, 1.3, 1.353]) assert.equal(S.finePrintPinned(scale, 844), true, `scale ${scale}`);
  assert.equal(S.finePrintPinned(1.15, 640), true); // small Android
  assert.equal(S.finePrintPinned(1.3, 640), false); // small Android, large text: pinned, the games card is off screen (seen)
  assert.equal(S.finePrintPinned(1.3, 667), true); // E6b: shorter lines fit on a 667 pt phone with large text
  assert.equal(S.finePrintPinned(1.25, 640), true); // E6b
  assert.equal(S.finePrintPinned(1.5, 844), false);
  assert.equal(S.finePrintPinned(2, 932), false);
  assert.equal(S.finePrintPinned(1.3, 568), false); // very short screen
});

test('E6: terms, the why of the location and the 24 h note live in one block, outside the scroll when pinned', () => {
  const code = src('screens/chat/ChatRoomScreen.tsx');
  const block = code.slice(code.indexOf('const finePrint ='), code.indexOf('const finePrint =') + 1200);
  const order = ['<EntryLegalLine', 'testID="chat-geo-why"', 'testID="chat-retention-24h"'].map((mark) => block.indexOf(mark));
  assert.ok(order.every((at) => at >= 0) && order[0] < order[1] && order[1] < order[2], String(order));
  assert.match(code, /\{!finePrintFixed \? finePrint : null\}/);
  assert.match(code, /\{!gateRefused && finePrintFixed \? finePrint : null\}\s*[\s\S]{0,400}testID="chat-enter"/);
  assert.doesNotMatch(src('components/match/MatchEntryNotice.tsx').split('export function MatchEntryNotice')[1], /entry\.legalPrefix/);
});

test('E6b: on a short screen the sheet closes its spacing, so the games card is whole above the fixed lines', () => {
  assert.equal(S.sheetGap(640), 12);
  assert.equal(S.sheetGap(699), 12);
  assert.equal(S.sheetGap(844), 16); // iPhone: unchanged
  assert.match(src('screens/chat/ChatRoomScreen.tsx'), /gap: sheetGap\(windowHeight\)/);
});
