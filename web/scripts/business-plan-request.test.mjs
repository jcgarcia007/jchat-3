// Unit tests for lib/businessPlanRequest.ts (POST /api/business-plan-request): closed by default in production, JSON only, own origins only.
// No real hCaptcha and no Supabase: every dependency is a fake. Run from web/:
//   node --test scripts/business-plan-request.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'bpr-'));
for (const name of ['embedOrigins', 'clientIp', 'businessPlanRequest']) {
  const src = readFileSync(new URL(`../lib/${name}.ts`, import.meta.url), 'utf8');
  const out = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText
    .replace(/from (["'])@\/lib\/(\w+)\1/g, 'from "./$2.mjs"');
  writeFileSync(join(dir, `${name}.mjs`), out);
}
const { handleBusinessPlanRequest, isOwnRequest, isJsonContentType } = await import(pathToFileURL(join(dir, 'businessPlanRequest.mjs')).href);

const PROD = { NODE_ENV: 'production', HCAPTCHA_SECRET: 'h-secret', IP_HASH_SECRET: 'ip-secret' };
const GOOD_BODY = { business_name: 'Bar X', locations_count: 2, phone: '', email: 'a@b.co', message: 'hi', locale: 'es', captcha_token: 'tok' };

function harness(over = {}) {
  const calls = { submit: [], fetch: [], logs: [] };
  const deps = {
    env: PROD,
    fetchImpl: async (url, init) => { calls.fetch.push({ url, init }); return { json: async () => ({ success: true }) }; },
    adminConfigured: true,
    submit: async (args) => { calls.submit.push(args); return { data: { ok: true }, error: null }; },
    getUserId: async () => null,
    logError: (m) => calls.logs.push(m),
    ...over,
  };
  return { deps, calls };
}
function request({ headers = {}, body = GOOD_BODY, raw } = {}) {
  return new Request('https://jchat.cloud/api/business-plan-request', {
    method: 'POST',
    headers: { 'content-type': 'application/json', origin: 'https://jchat.cloud', host: 'jchat.cloud', ...headers },
    body: raw ?? JSON.stringify(body),
  });
}
const run = async (req, over) => { const h = harness(over); const res = await handleBusinessPlanRequest(req, h.deps); return { res, body: await res.json(), ...h }; };

test('production without HCAPTCHA_SECRET answers 500 and names the variable, not a value', async () => {
  const { res, body, calls } = await run(request(), { env: { NODE_ENV: 'production', IP_HASH_SECRET: 'ip-secret' } });
  assert.equal(res.status, 500);
  assert.deepEqual(body, { ok: false, code: 'ERROR' });
  assert.equal(calls.logs.length, 1);
  assert.match(calls.logs[0], /HCAPTCHA_SECRET/);
  assert.doesNotMatch(calls.logs[0], /ip-secret/);
  assert.equal(calls.submit.length, 0);
});

test('production without IP_HASH_SECRET answers 500 and names the variable', async () => {
  const { res, calls } = await run(request(), { env: { NODE_ENV: 'production', HCAPTCHA_SECRET: 'h-secret' } });
  assert.equal(res.status, 500);
  assert.match(calls.logs[0], /IP_HASH_SECRET/);
  assert.doesNotMatch(calls.logs[0], /HCAPTCHA_SECRET/);
  assert.equal(calls.submit.length, 0);
});

test('production with both secrets missing names both; blank values count as missing', async () => {
  const { res, calls } = await run(request(), { env: { NODE_ENV: 'production', HCAPTCHA_SECRET: '  ', IP_HASH_SECRET: '' } });
  assert.equal(res.status, 500);
  assert.match(calls.logs[0], /HCAPTCHA_SECRET, IP_HASH_SECRET/);
});

test('outside production the old behaviour stays: no secrets, captcha off, default salt', async () => {
  const { res, body, calls } = await run(request({ headers: { 'x-real-ip': '1.2.3.4' }, body: { ...GOOD_BODY, captcha_token: undefined } }), { env: { NODE_ENV: 'development' } });
  assert.equal(res.status, 200);
  assert.deepEqual(body, { ok: true });
  assert.equal(calls.fetch.length, 0);
  assert.match(calls.submit[0].p_ip_hash, /^[0-9a-f]{64}$/);
});

test('wrong content type: 415 INVALID, nothing submitted', async () => {
  for (const ct of ['text/plain', 'application/x-www-form-urlencoded', 'application/jsonx', '']) {
    const { res, body, calls } = await run(request({ headers: { 'content-type': ct } }));
    assert.equal(res.status, 415, JSON.stringify(ct));
    assert.deepEqual(body, { ok: false, code: 'INVALID' });
    assert.equal(calls.submit.length, 0);
  }
});

test('application/json with parameters is accepted', async () => {
  assert.equal(isJsonContentType('application/json; charset=utf-8'), true);
  assert.equal(isJsonContentType('Application/JSON'), true);
  assert.equal(isJsonContentType(null), false);
  const { res } = await run(request({ headers: { 'content-type': 'application/json; charset=utf-8' } }));
  assert.equal(res.status, 200);
});

test('foreign Origin: 403, nothing submitted, captcha not even called', async () => {
  for (const origin of ['https://evil.example', 'https://jchat.cloud.evil.example', 'http://jchat.cloud', 'https://evil-jchat.cloud', 'null']) {
    const { res, calls } = await run(request({ headers: { origin } }));
    assert.equal(res.status, 403, origin);
    assert.equal(calls.submit.length, 0);
    assert.equal(calls.fetch.length, 0);
  }
});

test('own Origin passes: production domain, a subdomain, the host the request was sent to (preview), localhost in development', async () => {
  for (const [origin, headers] of [
    ['https://jchat.cloud', {}],
    ['https://www.jchat.cloud', {}],
    ['https://jchat-3-git-feature-otunity.vercel.app', { host: 'jchat-3-git-feature-otunity.vercel.app' }],
    ['https://jchat-3-git-feature-otunity.vercel.app', { host: 'internal', 'x-forwarded-host': 'jchat-3-git-feature-otunity.vercel.app' }],
  ]) {
    const { res } = await run(request({ headers: { origin, ...headers } }));
    assert.equal(res.status, 200, origin);
  }
  const localProd = await run(request({ headers: { origin: 'http://localhost:3100', host: 'localhost:3100' } }));
  assert.equal(localProd.res.status, 200, 'a local production build on localhost');
  const dev = await run(request({ headers: { origin: 'http://localhost:3000', host: 'localhost:3000' } }), { env: { NODE_ENV: 'development' } });
  assert.equal(dev.res.status, 200);
});

test('a foreign page cannot borrow our host: Origin must match, not just any host header', async () => {
  const { res } = await run(request({ headers: { origin: 'https://evil.example', host: 'jchat-3.vercel.app' } }));
  assert.equal(res.status, 403);
});

test('no Origin: Sec-Fetch-Site decides when present', () => {
  const h = (site) => ({ get: (n) => (n === 'sec-fetch-site' ? site : null) });
  assert.equal(isOwnRequest(h('same-origin'), true), true);
  assert.equal(isOwnRequest(h('cross-site'), true), false);
  assert.equal(isOwnRequest(h('same-site'), true), false);
  assert.equal(isOwnRequest(h('none'), true), false);
  assert.equal(isOwnRequest(h(null), true), true); // curl / server-to-server: no browser CSRF vector, the captcha and rate limits apply
});

test('no Origin through the handler: same-origin passes, cross-site is 403', async () => {
  const noOrigin = (site) => { const r = request({ headers: { ...(site ? { 'sec-fetch-site': site } : {}) } }); r.headers.delete('origin'); return r; };
  assert.equal((await run(noOrigin('same-origin'))).res.status, 200);
  assert.equal((await run(noOrigin('cross-site'))).res.status, 403);
});

test('missing captcha token in production: 400 CAPTCHA, hCaptcha not called, nothing submitted', async () => {
  const { res, body, calls } = await run(request({ body: { ...GOOD_BODY, captcha_token: undefined } }));
  assert.equal(res.status, 400);
  assert.deepEqual(body, { ok: false, code: 'CAPTCHA' });
  assert.equal(calls.fetch.length, 0);
  assert.equal(calls.submit.length, 0);
});

test('captcha rejected by hCaptcha or unreachable: 400 CAPTCHA', async () => {
  const rejected = await run(request(), { fetchImpl: async () => ({ json: async () => ({ success: false }) }) });
  assert.equal(rejected.res.status, 400);
  const down = await run(request(), { fetchImpl: async () => { throw new Error('network'); } });
  assert.equal(down.res.status, 400);
});

test('happy path: hCaptcha verified with the secret, RPC called with the cleaned fields and an HMAC (never the IP)', async () => {
  const { res, body, calls } = await run(
    request({ headers: { 'x-vercel-forwarded-for': '203.0.113.9' } }),
    { getUserId: async () => 'user-1' },
  );
  assert.equal(res.status, 200);
  assert.deepEqual(body, { ok: true });
  assert.equal(calls.fetch.length, 1);
  assert.equal(calls.fetch[0].url, 'https://api.hcaptcha.com/siteverify');
  assert.match(String(calls.fetch[0].init.body), /secret=h-secret/);
  assert.match(String(calls.fetch[0].init.body), /response=tok/);
  assert.equal(calls.submit.length, 1);
  const a = calls.submit[0];
  assert.equal(a.p_business_name, 'Bar X');
  assert.equal(a.p_locations_count, 2);
  assert.equal(a.p_email, 'a@b.co');
  assert.equal(a.p_user_id, 'user-1');
  assert.match(a.p_ip_hash, /^[0-9a-f]{64}$/);
  assert.ok(!JSON.stringify(a).includes('203.0.113.9'));
  assert.equal(calls.logs.length, 0);
});

test('the IP hash depends on IP_HASH_SECRET (no public default in production)', async () => {
  const a = await run(request({ headers: { 'x-real-ip': '1.1.1.1' } }), { env: { ...PROD, IP_HASH_SECRET: 'one' } });
  const b = await run(request({ headers: { 'x-real-ip': '1.1.1.1' } }), { env: { ...PROD, IP_HASH_SECRET: 'two' } });
  assert.notEqual(a.calls.submit[0].p_ip_hash, b.calls.submit[0].p_ip_hash);
});

test('invalid bodies: 422 INVALID', async () => {
  for (const raw of ['not json', 'null', '[]', '"x"', JSON.stringify({ ...GOOD_BODY, locations_count: 1.5 }), JSON.stringify({ ...GOOD_BODY, email: 3 })]) {
    const { res, body, calls } = await run(request({ raw }));
    assert.equal(res.status, 422, raw);
    assert.deepEqual(body, { ok: false, code: 'INVALID' });
    assert.equal(calls.submit.length, 0);
  }
});

test('RPC answers: RATE_LIMIT 429, other not-ok 422, transport error 500', async () => {
  const rate = await run(request(), { submit: async () => ({ data: { ok: false, code: 'RATE_LIMIT' }, error: null }) });
  assert.equal(rate.res.status, 429);
  assert.deepEqual(rate.body, { ok: false, code: 'RATE_LIMIT' });
  const bad = await run(request(), { submit: async () => ({ data: { ok: false, code: 'INVALID' }, error: null }) });
  assert.equal(bad.res.status, 422);
  const err = await run(request(), { submit: async () => ({ data: null, error: { message: 'boom' } }) });
  assert.equal(err.res.status, 500);
  assert.match(err.calls.logs[0], /boom/);
});

test('server key not configured: 500 ERROR', async () => {
  const { res, calls } = await run(request(), { adminConfigured: false });
  assert.equal(res.status, 500);
  assert.match(calls.logs[0], /SB_SECRET_KEY/);
});
