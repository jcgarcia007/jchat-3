// Unit tests for the payments switch (Lote H): utils/paymentsSwitch.ts, the PAYMENTS_DISABLED mapping of paymentsNotEnabled / giftHold,
// and the wiring (no raw error text). Run from mobile/:  node --test scripts/payments-switch.test.mjs
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'pay-switch-'));
mkdirSync(join(dir, 'utils'));
for (const name of ['paymentsSwitch', 'paymentsNotEnabled', 'giftHold']) {
  const src = readFileSync(new URL(`../utils/${name}.ts`, import.meta.url), 'utf8');
  const out = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText.replace(/from '\.\/(\w+)'/g, "from './$1.mjs'");
  writeFileSync(join(dir, 'utils', `${name}.mjs`), out);
}
const load = (n) => import(pathToFileURL(join(dir, 'utils', `${n}.mjs`)).href);
const { createPaymentsSwitch, isPaymentsDisabledError } = await load('paymentsSwitch');
const { isPaymentsNotEnabled } = await load('paymentsNotEnabled');
const { giftHoldFailure } = await load('giftHold');

test('isPaymentsDisabledError: the body, the code, the message', () => {
  assert.equal(isPaymentsDisabledError({ error: 'PAYMENTS_DISABLED' }), true);
  assert.equal(isPaymentsDisabledError({ code: 'PAYMENTS_DISABLED', message: 'x' }), true);
  assert.equal(isPaymentsDisabledError(new Error('PAYMENTS_DISABLED')), true);
  assert.equal(isPaymentsDisabledError('PAYMENTS_DISABLED'), true);
  assert.equal(isPaymentsDisabledError({ status: 503, message: 'PAYMENTS_DISABLED' }), true);
});
test('isPaymentsDisabledError: other errors are not it', () => {
  assert.equal(isPaymentsDisabledError(new Error('Network request failed')), false);
  assert.equal(isPaymentsDisabledError({ code: 'venue_closed' }), false);
  assert.equal(isPaymentsDisabledError({ message: 'NOT_PAYMENTS_DISABLED_AT_ALL_x' }), false);
  assert.equal(isPaymentsDisabledError(null), false);
  assert.equal(isPaymentsDisabledError(undefined), false);
  assert.equal(isPaymentsDisabledError(503), false);
});

test('the notice is shown for PAYMENTS_DISABLED like for a venue without payments', () => {
  assert.equal(isPaymentsNotEnabled({ code: 'PAYMENTS_DISABLED', status: 503 }), true);
  assert.equal(isPaymentsNotEnabled(Object.assign(new Error('PAYMENTS_DISABLED'), { status: 503 })), true);
  assert.equal(isPaymentsNotEnabled({ code: 'payments_not_enabled' }), true);
  assert.equal(isPaymentsNotEnabled(new Error('Network request failed')), false);
});

test('gift hold: PAYMENTS_DISABLED gets a stable code and never the raw text as the message', () => {
  assert.deepEqual(giftHoldFailure({ error: 'PAYMENTS_DISABLED' }, 'generic'), { code: 'PaymentsDisabled', message: 'generic' });
  assert.deepEqual(giftHoldFailure({ error: 'Gift is not open', code: 'gift_not_open' }, 'generic'), { code: 'gift_not_open', message: 'Gift is not open' });
});

function clock() {
  let t = 1_000;
  return { now: () => t, tick: (ms) => { t += ms; } };
}

test('switch: true -> on, false -> off, cached for the TTL, asked again afterwards', async () => {
  const c = clock();
  let calls = 0;
  let answer = false;
  const sw = createPaymentsSwitch({ read: async () => { calls += 1; return answer; }, now: c.now, ttlMs: 60_000 });
  assert.equal(await sw.check(), 'off');
  answer = true;
  c.tick(59_000);
  assert.equal(await sw.check(), 'off'); // still cached
  assert.equal(calls, 1);
  c.tick(2_000);
  assert.equal(await sw.check(), 'on');
  assert.equal(calls, 2);
});

test('switch: concurrent checks share one read', async () => {
  let calls = 0;
  const sw = createPaymentsSwitch({ read: async () => { calls += 1; return true; } });
  const all = await Promise.all([sw.check(), sw.check(), sw.check()]);
  assert.deepEqual(all, ['on', 'on', 'on']);
  assert.equal(calls, 1);
});

test('switch: a failed read (network, RPC not deployed) is unknown, never off', async () => {
  const c = clock();
  const sw = createPaymentsSwitch({ read: async () => { throw new Error('Network request failed'); }, now: c.now });
  assert.equal(await sw.check(), 'unknown');
  const missing = createPaymentsSwitch({ read: async () => { throw { code: 'PGRST202', message: 'Could not find the function public.platform_payments_enabled' }; } });
  assert.equal(await missing.check(), 'unknown');
  const weird = createPaymentsSwitch({ read: async () => null });
  assert.equal(await weird.check(), 'unknown');
});

test('switch: unknown is retried after a short wait, not on every call', async () => {
  const c = clock();
  let calls = 0;
  let fail = true;
  const sw = createPaymentsSwitch({ read: async () => { calls += 1; if (fail) throw new Error('offline'); return false; }, now: c.now, unknownTtlMs: 10_000 });
  assert.equal(await sw.check(), 'unknown');
  assert.equal(await sw.check(), 'unknown');
  assert.equal(calls, 1);
  fail = false;
  c.tick(10_001);
  assert.equal(await sw.check(), 'off');
  assert.equal(calls, 2);
});

test('switch: a read that fails with PAYMENTS_DISABLED is off', async () => {
  const sw = createPaymentsSwitch({ read: async () => { throw { status: 503, message: 'PAYMENTS_DISABLED' }; } });
  assert.equal(await sw.check(), 'off');
});

test('switch: noteDisabled turns it off until reset', async () => {
  const sw = createPaymentsSwitch({ read: async () => true });
  assert.equal(await sw.check(), 'on');
  sw.noteDisabled();
  assert.equal(await sw.check(), 'off');
  sw.reset();
  assert.equal(await sw.check(), 'on');
});

test('wiring: the checkout, gifts and terminal use the switch; the notice text is the existing one in es and en', () => {
  const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
  const checkout = read('../screens/checkout/CheckoutScreen.tsx');
  assert.match(checkout, /arePaymentsOff\(\)/);
  assert.match(checkout, /result\.code === 'PaymentsDisabled'/);
  assert.match(read('../components/gift/GiftSheet.tsx'), /usePaymentsOff\(\)/);
  assert.match(read('../services/terminal.ts'), /disabledCode\(message\)/);
  assert.match(read('../services/stripe.ts'), /PAYMENTS_DISABLED_CODE/);
  for (const lang of ['es', 'en']) {
    const pos = JSON.parse(read(`../i18n/locales/${lang}/pos.json`));
    const errors = JSON.parse(read(`../i18n/locales/${lang}/errors.json`));
    assert.equal(errors.app.PAYMENTS_DISABLED, pos.checkout.paymentsNotEnabled);
  }
});
