// E6 — a table link or QR only PROPOSES the table: nothing is claimed until the person presses Enter.
// Run from mobile/:  node --test scripts/entry-table.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

import {
  clearEntryTableToken,
  confirmEntryTable,
  getEntryTableToken,
  proposeEntryTable,
  proposedTableFor,
} from '../services/venueTable.ts';

const src = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const claims = () => {
  const calls = [];
  return { calls, claim: (token) => calls.push(token) };
};

test('proposing a table writes nothing: no menu token until Enter', () => {
  clearEntryTableToken();
  proposeEntryTable('n1', 'room-1', 'tok-mesa-2');
  assert.equal(getEntryTableToken('room-1'), null);
});

test('the proposal belongs to the entry that brought it (its nonce and room)', () => {
  proposeEntryTable('n2', 'room-1', 'tok-mesa-2');
  assert.deepEqual(proposedTableFor('n2', 'room-1'), { nonce: 'n2', roomId: 'room-1', token: 'tok-mesa-2' });
  assert.deepEqual(proposedTableFor('n2', 'room-1'), proposedTableFor('n2', 'room-1')); // reading it again is safe
  assert.equal(proposedTableFor('nearby-nonce', 'room-1'), null); // a later entry without a table never picks it up
  assert.equal(proposedTableFor('n2', 'room-9'), null);
  assert.equal(proposedTableFor(undefined, 'room-1'), null);
});

test('Enter: the proposed table is claimed and handed to the menu', () => {
  clearEntryTableToken();
  proposeEntryTable('n3', 'room-1', 'tok-mesa-2');
  const { calls, claim } = claims();
  confirmEntryTable(proposedTableFor('n3', 'room-1'), { staff: false, claim });
  assert.deepEqual(calls, ['tok-mesa-2']);
  assert.equal(getEntryTableToken('room-1'), 'tok-mesa-2');
});

test('Enter as owner or employee: never anchored to a table', () => {
  proposeEntryTable('n4', 'room-1', 'tok-mesa-2');
  const { calls, claim } = claims();
  confirmEntryTable(proposedTableFor('n4', 'room-1'), { staff: true, claim });
  assert.deepEqual(calls, []);
});

test('Enter with nothing proposed (nearby, map, or after "Not now") claims nothing', () => {
  const { calls, claim } = claims();
  confirmEntryTable(null, { staff: false, claim });
  assert.deepEqual(calls, []);
});

test('Enter from a link without a table drops the previous table of the menu', () => {
  proposeEntryTable('n5', 'room-1', 'tok-mesa-1');
  confirmEntryTable(proposedTableFor('n5', 'room-1'), { staff: false, claim: () => {} });
  proposeEntryTable('n6', 'room-1', null);
  confirmEntryTable(proposedTableFor('n6', 'room-1'), { staff: false, claim: () => {} });
  assert.equal(getEntryTableToken('room-1'), null);
});

test('the link handler no longer claims; the sheet claims on Enter and forgets on Cancel', () => {
  const nav = src('navigation/AppNavigator.tsx');
  assert.doesNotMatch(nav, /claimMyTable|setEntryTableToken/);
  assert.match(nav, /proposeEntryTable\(nonce, entry\.roomId, entry\.tableQrToken\)/);
  const screen = src('screens/chat/ChatRoomScreen.tsx');
  const enter = screen.slice(screen.indexOf('const handleEnter'), screen.indexOf('const handleBack'));
  const cancel = screen.slice(screen.indexOf('const handleSheetCancel'), screen.indexOf('const gateRefused'));
  assert.ok(enter.indexOf('confirmEntryTable(') > enter.indexOf('geoGate.checkAndEnter()'), 'claimed after the location gate');
  assert.ok(enter.indexOf('confirmEntryTable(') > enter.indexOf('venue.startSession('), 'claimed after the session starts');
  assert.ok(enter.indexOf('confirmEntryTable(') > enter.lastIndexOf('acknowledgeTable()'), '"Show my table" is saved first');
  assert.match(cancel, /proposedTableRef\.current = null/);
  assert.doesNotMatch(cancel, /confirmEntryTable|claimMyTable/);
});
