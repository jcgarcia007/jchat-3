// E6 — "Leave the venue" takes the person out on the server right away (migration 303), and leaving never depends on it.
// Run from mobile/:  node --test scripts/leave-venue.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

import { bestEffortWithin } from '../utils/bestEffort.ts';

const src = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('the call went through → true', async () => {
  assert.equal(await bestEffortWithin(async () => ({ error: null }), 50), true);
});

test('server error (e.g. 303 not applied yet) or no network → false, never throws', async () => {
  assert.equal(await bestEffortWithin(async () => ({ error: { message: 'function not found' } }), 50), false);
  assert.equal(await bestEffortWithin(async () => { throw new Error('offline'); }, 50), false);
});

test('a call that hangs does not hold the person inside', async () => {
  const started = Date.now();
  assert.equal(await bestEffortWithin(() => new Promise(() => {}), 40), false);
  assert.ok(Date.now() - started < 1000);
});

test('the RPC is leave_venue with the venue only', () => {
  assert.match(src('services/venuePresence.ts'), /rpc\('leave_venue' as never, \{ p_business: businessId \} as never\)/);
});

test('leaving on purpose (button, menu or switching venue) asks the server BEFORE closing the session, then signals the others', () => {
  const code = src('context/VenueSessionContext.tsx');
  const leave = code.slice(code.indexOf('const leaveVenue ='), code.indexOf('const startSession ='));
  const change = code.slice(code.indexOf('const startSession ='), code.indexOf("endSession('switch')"));
  for (const block of [leave, change]) {
    const server = block.indexOf('await leaveVenueNow(');
    assert.ok(server >= 0, 'calls leaveVenueNow');
    assert.ok(block.indexOf("endSession('") === -1 || server < block.indexOf("endSession('"), 'before endSession');
  }
  const now = code.slice(code.indexOf('async function leaveVenueNow'), code.indexOf('async function leaveVenueNow') + 500);
  assert.ok(now.indexOf('await leaveVenueOnServer(') >= 0 && now.indexOf('await leaveVenueOnServer(') < now.indexOf('signalPresenceChange('), now);
});

test('being outside or expelled is not changed: it still uses venue_session_end', () => {
  const end = src('context/VenueSessionContext.tsx');
  assert.match(end, /if \(reason === 'outside' \|\| reason === 'expelled'\) \{\s*void endVenueSessionOnServer\(/);
});
