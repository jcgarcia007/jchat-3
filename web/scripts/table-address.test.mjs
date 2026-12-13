// lib/tableAddress.ts: the readable address of a table is shown ONLY when the chat web app and the server accept it.
// Run from web/:  node --test scripts/table-address.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { loadTs } from './_load-ts.mjs';

const { readableTableSegment, readableTableAddress } = await loadTs(new URL('../lib/tableAddress.ts', import.meta.url).pathname);

// The two rules it has to agree with (read from the sources, so a change there breaks this test):
const parser = readFileSync(new URL('../../mobile/utils/entryUrl.ts', import.meta.url), 'utf8');
const TABLE_RE = new RegExp(/const TABLE_RE = \/(.+)\/;/.exec(parser)[1]);
/** resolve_venue_entry: lower(t.label) in (p_label, 't' || p_label, 'mesa ' || p_label) */
const serverMatches = (label, p) => [p, `t${p}`, `mesa ${p}`].includes(label.toLowerCase());

test('labels that resolve get a segment that the parser and the server accept', () => {
  for (const [label, want] of [['8', '8'], ['T8', '8'], ['Mesa 1', '1'], ['mesa 12', '12'], ['Bar', 'bar'], ['loko', 'loko'], ['VIP', 'vip'], ['  Bar  ', null]]) {
    const got = readableTableSegment(label);
    assert.equal(got, want, label);
    if (got) {
      assert.ok(TABLE_RE.test(`${got}-k3f9`), `parser accepts ${got}`);
      assert.ok(serverMatches(label, got), `server matches ${label} with ${got}`);
    }
  }
});

test('labels the door cannot resolve get no address (better none than one that fails)', () => {
  for (const label of ['Table 1', 'Terrace 2', 'Mesa del fondo', 'Mesa  1', 'Patio-3', 'Ñandú', 'ABCDEFGHI', 'T 8', '']) {
    assert.equal(readableTableSegment(label), null, JSON.stringify(label));
  }
});

test('the address uses the same host rule as the Enter button (venueHost)', () => {
  assert.equal(readableTableAddress(null, 'demo', 'Bar', 'k3f9'), 'demo.jchat.cloud/bar-k3f9');
  assert.equal(readableTableAddress('casa', 'demo', 'Mesa 2', 'k3f9'), 'casa.jchat.cloud/2-k3f9');
  assert.equal(readableTableAddress('evil.com#', 'demo', 'Bar', 'k3f9'), null);
  assert.equal(readableTableAddress(null, null, 'Bar', 'k3f9'), null);
  assert.equal(readableTableAddress(null, 'demo', 'Bar', null), null);
  assert.equal(readableTableAddress(null, 'demo', 'Table 1', 'k3f9'), null);
});
