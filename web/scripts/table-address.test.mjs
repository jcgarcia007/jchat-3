// lib/tableAddress.ts: the readable address of a table — <venue>.jchat.cloud/<mesa>-<código> — for ANY table name.
// Run from web/:  node --test scripts/table-address.test.mjs
import assert from 'node:assert/strict';
import test from 'node:test';
import { loadTs } from './_load-ts.mjs';

const lib = await loadTs(new URL('../lib/tableAddress.ts', import.meta.url).pathname);
const { readableTableSegment, readableTableAddress, confirmedTableAddress } = lib;
// The parser of the INSTALLED app (not modified): whatever the panel prints has to get through it.
const { parseEntryUrl } = await loadTs(new URL('../../mobile/utils/entryUrl.ts', import.meta.url).pathname);

const CASES = [
  ['Table 1', 'table1'], ['Mesa 1', 'mesa1'], ['Mesa 12', 'mesa12'], ['T1', 't1'], ['1', '1'], ['VIP', 'vip'], ['VIP 2', 'vip2'],
  ['Terraza Norte', 'terrazan'], ['Ñandú', 'nandu'], ['Patio-3', 'patio3'], ['  Bar  ', 'bar'], ['Salón privado', 'salonpri'],
  ['🍺🍺', 'mesa'], ['#', 'mesa'], ['', 'mesa'],
];

test('every table name gives a segment the installed app accepts', () => {
  for (const [label, want] of CASES) {
    assert.equal(readableTableSegment(label), want, JSON.stringify(label));
    const parsed = parseEntryUrl(`https://demo.jchat.cloud/${readableTableSegment(label)}-k3f9`);
    assert.deepEqual(parsed, { kind: 'table', venue: 'demo', label: want, code: 'k3f9' }, JSON.stringify(label));
  }
});

test('the address uses the same host rule as the Enter button (venueHost)', () => {
  assert.equal(readableTableAddress(null, 'demo', 'Table 1', 'k3f9'), 'demo.jchat.cloud/table1-k3f9');
  assert.equal(readableTableAddress('casa', 'demo', 'Mesa 2', 'k3f9'), 'casa.jchat.cloud/mesa2-k3f9');
  assert.equal(readableTableAddress('evil.com#', 'demo', 'Bar', 'k3f9'), null);
  assert.equal(readableTableAddress(null, null, 'Bar', 'k3f9'), null);
  assert.equal(readableTableAddress(null, 'demo', 'Bar', null), null);
});

test('the address is shown only when the door answers with THIS table', async () => {
  const asked = [];
  const door = (answer) => async (args) => { asked.push(args); return answer; };
  const ok = await confirmedTableAddress(door([{ table_qr_token: 'tok-1' }]), null, 'demo', 'Table 1', 'k3f9', 'tok-1');
  assert.equal(ok, 'demo.jchat.cloud/table1-k3f9');
  assert.deepEqual(asked[0], { p_venue: 'demo', p_label: 'table1', p_code: 'k3f9' });
  // Server without migration 297 (no row), another table, an error: no address rather than one that fails.
  assert.equal(await confirmedTableAddress(door([]), null, 'demo', 'Table 1', 'k3f9', 'tok-1'), null);
  assert.equal(await confirmedTableAddress(door(null), null, 'demo', 'Table 1', 'k3f9', 'tok-1'), null);
  assert.equal(await confirmedTableAddress(door([{ table_qr_token: 'tok-2' }]), null, 'demo', 'Table 1', 'k3f9', 'tok-1'), null);
  assert.equal(await confirmedTableAddress(async () => { throw new Error('net'); }, null, 'demo', 'Table 1', 'k3f9', 'tok-1'), null);
  const before = asked.length;
  assert.equal(await confirmedTableAddress(door([{ table_qr_token: 'tok-1' }]), null, null, 'Bar', 'k3f9', 'tok-1'), null);
  assert.equal(asked.length, before, 'no address, no request');
});
