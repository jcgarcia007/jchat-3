// E6m: the dashboard shows its own text for the server's `rate_limit` (311) and refused files (308 / 312). Run from web/:  node --test scripts/limit-errors.test.mjs
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const load = async (p) => {
  const out = join(mkdtempSync(join(tmpdir(), 'limit-')), 'm.mjs');
  writeFileSync(out, ts.transpileModule(read(p), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
  return import(pathToFileURL(out).href);
};
const violation = (n) => ({ code: '23514', message: `new row for relation "posts" violates check constraint "${n}"` });

test('same rules as the app: exact matches only', async () => {
  const { limitKind } = await load('lib/limitErrors.ts');
  assert.equal(limitKind({ code: 'P0001', message: 'rate_limit' }), 'rate_limit');
  assert.equal(limitKind({ code: '23514', message: 'media_source_invalid' }), 'media_refused');
  assert.equal(limitKind(violation('posts_media_urls_too_many_media')), 'media_refused');
  for (const m of ['message_media_source_invalid', 'dm_media_source_invalid']) assert.equal(limitKind({ code: '23514', message: m }), 'media_refused', m);
  for (const other of [{ code: 'P0001', message: 'gift_rate_limit' }, { code: '42501', message: 'rate_limit' }, violation('posts_caption_too_long'), new Error('boom'), null]) assert.equal(limitKind(other), null);
  const body = (s) => s.slice(s.indexOf('export type'));
  assert.equal(body(read('lib/limitErrors.ts')), body(read('../mobile/utils/limitErrors.ts')), 'the two copies must not drift');
});

test('texts in both languages', () => {
  for (const [lang, rate, media] of [['es', 'Vas muy rápido. Espera un momento e inténtalo de nuevo.', 'No se pudo usar ese archivo.'], ['en', "You're going too fast. Wait a moment and try again.", "That file couldn't be used."]]) {
    const d = JSON.parse(read(`messages/${lang}.json`)).dashboardCommon;
    assert.deepEqual([d.rate_limit, d.media_refused, d.todReason_rate_limit], [rate, media, rate]);
  }
});

test('posts, live chat and the official round use it', () => {
  for (const f of ['app/dashboard/posts/page.tsx', 'components/dashboard/LiveChat.tsx']) assert.match(read(f), /const limit = limitKind\(e\);/, f);
  const tod = read('app/dashboard/truth-or-dare/page.tsx');
  assert.match(tod, /limitKind\(rpcErr\) === "rate_limit"/);
});
