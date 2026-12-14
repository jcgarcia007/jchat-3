// Migration 301: the name in Match and gift pushes is the one chosen at the venue. DMs keep the real one unless the chat is
// the ephemeral Match chat of a venue. Run from mobile/:  node --test scripts/venue-push-name.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import ts from 'typescript';

const readRepo = (p) => readFileSync(new URL(`../../${p}`, import.meta.url), 'utf8');
const load = (p) => {
  const js = ts.transpileModule(readRepo(p), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText;
  const mod = { exports: {} };
  new Function('module', 'exports', js)(mod, mod.exports);
  return mod.exports;
};
const { venuePushName } = load('supabase/functions/_shared/venuePushName.ts');

const admin = (result) => ({ rpc: async (fn, args) => { admin.last = { fn, args }; if (result instanceof Error) throw result; return result; } });
const real = async () => 'Ana Pérez';

test('the venue name, asked with the venue and the person', async () => {
  assert.equal(await venuePushName(admin({ data: 'Zorro', error: null }), 'biz', 'u1', real), 'Zorro');
  assert.deepEqual(admin.last, { fn: 'venue_push_name', args: { p_business: 'biz', p_user: 'u1' } });
});

test('a server without migration 301 behaves as before', async () => {
  assert.equal(await venuePushName(admin({ data: null, error: { code: 'PGRST202' } }), 'biz', 'u1', real), 'Ana Pérez');
  assert.equal(await venuePushName(admin({ data: null, error: { code: '42883' } }), 'biz', 'u1', real), 'Ana Pérez');
});

test('any other failure or an empty answer gives no name (neutral text), never the real one', async () => {
  assert.equal(await venuePushName(admin({ data: null, error: { code: '57014' } }), 'biz', 'u1', real), null);
  assert.equal(await venuePushName(admin(new Error('network')), 'biz', 'u1', real), null);
  assert.equal(await venuePushName(admin({ data: null, error: null }), 'biz', 'u1', real), null);
});

test('without a venue (permanent DM, old payload) the public name stays', async () => {
  assert.equal(await venuePushName(admin({ data: 'Zorro', error: null }), null, 'u1', real), 'Ana Pérez');
});

test('send-push uses it for Match, gifts and the ephemeral Match chat', () => {
  const src = readRepo('supabase/functions/send-push/index.ts');
  assert.match(src, /select\("user_a, user_b, ephemeral_business_id"\)/);
  assert.equal(src.match(/venuePushName\(/g).length, 3);
});
