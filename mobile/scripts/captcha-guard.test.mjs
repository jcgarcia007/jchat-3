// OTA-1 (2026-12-11): the hCaptcha sitekey can no longer go missing in silence. Order of resolution, the kill-switch only in development or with the explicit
// placeholder, what is logged when the server rejects the captcha, the preflight check and the verifier of the published manifest (sample data, no network).
// Run from mobile/:  node --test scripts/captcha-guard.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';
import { checkSiteKey } from './preflight-eas.mjs';
import { checkManifest, fetchManifest, parseManifestResponse, PROJECT_ID } from './verify-ota-manifest.mjs';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const code = (p) => read(p).replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
const dir = mkdtempSync(join(tmpdir(), 'captcha-guard-'));
writeFileSync(join(dir, 'captchaSiteKey.mjs'), ts.transpileModule(read('utils/captchaSiteKey.ts'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
const K = await import(pathToFileURL(join(dir, 'captchaSiteKey.mjs')).href);
const REAL = '11111111-2222-3333-4444-555555555555';

// ── resolution order ──────────────────────────────────────────────────────────────────────────────────────────
test('the sitekey comes first from the env var inlined by Metro, then from the manifest extra, then from the production constant', () => {
  assert.deepEqual(K.resolveSiteKey({ env: REAL, extra: 'other', isDev: false }), { siteKey: REAL, source: 'env', enabled: true });
  assert.deepEqual(K.resolveSiteKey({ env: undefined, extra: ` ${REAL} `, isDev: false }), { siteKey: REAL, source: 'config', enabled: true });
  assert.deepEqual(K.resolveSiteKey({ env: '', extra: undefined, isDev: false }), { siteKey: K.PRODUCTION_SITEKEY, source: 'fallback', enabled: true });
  // the 2026-12-11 failure: manifest without extra.hcaptchaSiteKey, build without the env var → the captcha stays ON with the production key
  const failure = K.resolveSiteKey({ env: undefined, extra: undefined, isDev: false });
  assert.equal(failure.enabled, true);
  assert.equal(failure.siteKey, K.PRODUCTION_SITEKEY);
});

test('a real key wins over the placeholder wherever it is', () => {
  assert.equal(K.resolveSiteKey({ env: K.PLACEHOLDER_SITEKEY, extra: REAL, isDev: false }).siteKey, REAL);
  assert.equal(K.resolveSiteKey({ env: REAL, extra: K.PLACEHOLDER_SITEKEY, isDev: true }).siteKey, REAL);
});

test('the kill-switch only works in development (no key anywhere) or with the explicit placeholder; a production build never goes quiet', () => {
  assert.deepEqual(K.resolveSiteKey({ env: undefined, extra: undefined, isDev: true }), { siteKey: '', source: 'dev-off', enabled: false });
  assert.deepEqual(K.resolveSiteKey({ env: K.PLACEHOLDER_SITEKEY, extra: undefined, isDev: false }), { siteKey: '', source: 'placeholder-off', enabled: false });
  for (const bad of [undefined, null, '', '   ', 42, {}]) assert.equal(K.resolveSiteKey({ env: bad, extra: bad, isDev: false }).enabled, true, `empty value ${JSON.stringify(bad)} must not turn the captcha off`);
});

test('the production constant is a hCaptcha sitekey (UUID) and the placeholder is not', () => {
  assert.match(K.PRODUCTION_SITEKEY, /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
  assert.notEqual(K.PRODUCTION_SITEKEY, K.PLACEHOLDER_SITEKEY);
});

test('captcha.shared.ts resolves with process.env (literal form, so Metro inlines it) + extra + __DEV__ and no longer has its own kill-switch', () => {
  const s = code('services/captcha.shared.ts');
  assert.match(s, /resolveSiteKey\(\{[\s\S]*env: process\.env\.EXPO_PUBLIC_HCAPTCHA_SITEKEY,[\s\S]*extra: Constants\.expoConfig\?\.extra\?\.hcaptchaSiteKey,[\s\S]*isDev: __DEV__/);
  assert.match(s, /isCaptchaEnabled: boolean = RESOLVED_SITE_KEY\.enabled/);
  assert.doesNotMatch(s, /PENDIENTE_SITEKEY/);
  for (const f of ['services/captcha.tsx', 'services/captcha.web.tsx']) assert.match(code(f), /from '\.\/captcha\.shared'/, `${f} shares the resolution`);
});

test('app.config.ts still passes the env var into extra.hcaptchaSiteKey (second path)', () => {
  assert.match(code('app.config.ts'), /hcaptchaSiteKey: process\.env\.EXPO_PUBLIC_HCAPTCHA_SITEKEY/);
});

// ── what is logged ───────────────────────────────────────────────────────────────────────────────────────────
test('captcha_failed is recognised and the log says where the key came from, with no personal data', () => {
  assert.equal(K.isCaptchaRejection({ code: 'captcha_failed', message: 'no captcha_token found' }), true);
  assert.equal(K.isCaptchaRejection({ message: 'captcha protection: request disallowed' }), true);
  assert.equal(K.isCaptchaRejection({ code: 'invalid_credentials', message: 'Invalid login credentials' }), false);
  assert.equal(K.isCaptchaRejection(null), false);
  const ctx = K.captchaRejectionContext({ where: 'login', source: 'fallback', enabled: true, tokenSent: false, code: 'captcha_failed' });
  assert.deepEqual(ctx, { where: 'login', sitekey_source: 'fallback', sitekey_present: true, token_sent: false, code: 'captcha_failed' });
  assert.equal(JSON.stringify(ctx).includes('@'), false);
});

test('login, register, forgot-password and change-password report a rejected captcha and show the clear captcha text', () => {
  for (const [f, where] of [['screens/auth/LoginEmailScreen.tsx', 'login'], ['screens/auth/RegisterStep2Screen.tsx', 'register'], ['screens/auth/ForgotPasswordScreen.tsx', 'forgot-password'], ['screens/settings/ChangePasswordScreen.tsx', 'change-password']]) {
    const s = code(f);
    assert.match(s, new RegExp(`reportCaptchaRejection\\('${where}'`), `${f} reports`);
    assert.match(s, /captcha\.errorTitle/, `${f} shows the captcha text`);
  }
  const r = code('services/captchaReport.ts');
  assert.match(r, /sitekey_source/);
  assert.doesNotMatch(r, /email|password|token:/i);
});

// ── preflight ────────────────────────────────────────────────────────────────────────────────────────────────
test('preflight fails when the resolved config has no sitekey or the placeholder, and passes with a real one', () => {
  assert.equal(checkSiteKey({ extra: { hcaptchaSiteKey: REAL } }).ok, true);
  assert.equal(checkSiteKey({ extra: {} }).ok, false);
  assert.equal(checkSiteKey({ extra: { hcaptchaSiteKey: '  ' } }).ok, false);
  assert.equal(checkSiteKey({}).ok, false);
  assert.equal(checkSiteKey({ extra: { hcaptchaSiteKey: 'PENDIENTE_SITEKEY' } }).ok, false);
  assert.match(checkSiteKey({ extra: {} }).line, /hcaptchaSiteKey/);
  const src = read('scripts/preflight-eas.mjs');
  assert.match(src, /--environment production/); // the message tells what to do
  assert.match(src, /EXPO_NO_DOTENV: '1'/); // same evaluation as eas update: no .env files
});

// ── verifier of the published manifest ───────────────────────────────────────────────────────────────────────
const multipart = (manifest) => `--BND\r\ncontent-disposition: form-data; name="manifest"\r\ncontent-type: application/json; charset=utf-8\r\n\r\n${JSON.stringify(manifest)}\r\n--BND\r\ncontent-disposition: form-data; name="extensions"\r\ncontent-type: application/json\r\n\r\n{"assetRequestHeaders":{}}\r\n--BND--`;
const CT = 'multipart/mixed; boundary=BND';
const good = { id: 'upd-good', createdAt: '2026-12-12T01:34:44.451Z', extra: { expoClient: { extra: { hcaptchaSiteKey: REAL, eas: {} } } } };
const bad = { id: 'upd-bad', createdAt: '2026-12-12T01:17:04.810Z', extra: { expoClient: { extra: { eas: {} } } } };

test('verifier: a manifest with the sitekey passes, one without it fails, and it prints id and date', () => {
  const ok = checkManifest('ios', parseManifestResponse(multipart(good), CT));
  assert.equal(ok.ok, true);
  assert.match(ok.line, /upd-good/);
  assert.match(ok.line, /2026-12-12T01:34:44/);
  const ko = checkManifest('android', parseManifestResponse(multipart(bad), CT));
  assert.equal(ko.ok, false);
  assert.match(ko.line, /upd-bad/);
  assert.equal(checkManifest('ios', null).ok, false);
  assert.equal(checkManifest('ios', { id: 'x', extra: { expoClient: { extra: { hcaptchaSiteKey: 'PENDIENTE_SITEKEY' } } } }).ok, false);
  assert.deepEqual(parseManifestResponse(JSON.stringify(good), 'application/json'), good);
  assert.equal(parseManifestResponse('garbage', CT), null);
});

test('verifier asks u.expo.dev for the production channel with the headers of the protocol, with a fake fetch (no network)', async () => {
  const calls = [];
  const fake = async (url, init) => { calls.push({ url, headers: init.headers }); return { ok: true, headers: { get: () => CT }, text: async () => multipart(good) }; };
  const m = await fetchManifest('ios', 'RUNTIME', fake);
  assert.deepEqual(m, good);
  assert.equal(calls[0].url, `https://u.expo.dev/${PROJECT_ID}`);
  assert.equal(PROJECT_ID, '6fd667cf-ddde-4236-83be-71b2477eaa0f');
  assert.deepEqual(calls[0].headers, { accept: 'multipart/mixed', 'expo-protocol-version': '1', 'expo-platform': 'ios', 'expo-runtime-version': 'RUNTIME', 'expo-channel-name': 'production' });
  assert.equal(await fetchManifest('ios', 'R', async () => ({ ok: false })), null);
});

test('the verifier is read-only and not an npm script (package.json scripts are part of the fingerprint)', () => {
  const s = code('scripts/verify-ota-manifest.mjs');
  assert.doesNotMatch(s, /method:\s*'(POST|PUT|PATCH|DELETE)'|execFile|writeFile/);
  assert.doesNotMatch(read('package.json'), /verify-ota-manifest/);
});
