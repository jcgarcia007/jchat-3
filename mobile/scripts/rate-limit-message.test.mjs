// E6m: the server's `rate_limit` (migration 311) and refused-file errors (308 / 312) show their own text, and only those.
// Run from mobile/:  node --test scripts/rate-limit-message.test.mjs
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import test from 'node:test';
import ts from 'typescript';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
const json = (lang, ns) => JSON.parse(read(`i18n/locales/${lang}/${ns}.json`));
const load = (rel, requires = {}) => {
  const out = ts.transpileModule(read(rel), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText;
  const m = { exports: {} };
  new Function('module', 'exports', 'require', 'console', out)(m, m.exports, (spec) => requires[spec], { warn() {} });
  return m.exports;
};
const limit = () => load('utils/limitErrors.ts');
const TEXT = {
  es: ['Vas muy rápido. Espera un momento e inténtalo de nuevo.', 'No se pudo usar ese archivo.'],
  en: ["You're going too fast. Wait a moment and try again.", "That file couldn't be used."],
};
const errorsFor = (lang) => {
  const res = json(lang, 'errors');
  const get = (key) => key.replace(/^errors:/, '').split('.').reduce((o, k) => o?.[k], res);
  const i18n = { exists: (k) => typeof get(k) === 'string', t: (k) => get(k) ?? k };
  return load('utils/errors.ts', { '@supabase/supabase-js': { isAuthError: () => false }, '../i18n': { default: i18n, __esModule: true }, './limitErrors': limit() });
};
const RATE = { code: 'P0001', message: 'rate_limit' };
const violation = (name, table = 'posts') => ({ code: '23514', message: `new row for relation "${table}" violates check constraint "${name}"` });

test('only the exact rate_limit error is a rate limit', () => {
  const { limitKind } = limit();
  assert.equal(limitKind(RATE), 'rate_limit');
  for (const other of [{ code: 'P0001', message: 'gift_rate_limit' }, { message: 'over_request_rate_limit' }, { code: '42501', message: 'rate_limit' }, { code: 'P0001', message: 'rate_limit_x' }, new Error('boom'), null, 'rate_limit']) {
    assert.equal(limitKind(other), null, JSON.stringify(other));
  }
});

test('only file errors are "that file could not be used"', () => {
  const { limitKind } = limit();
  assert.equal(limitKind({ code: '23514', message: 'media_source_invalid' }), 'media_refused');
  // the room and DM guards name theirs differently
  for (const m of ['message_media_source_invalid', 'dm_media_source_invalid']) assert.equal(limitKind({ code: '23514', message: m }), 'media_refused', m);
  assert.equal(limitKind({ code: '23514', message: 'other_media_source_invalid' }), null);
  for (const n of ['messages_media_url_too_long', 'dm_messages_voice_url_too_long', 'posts_media_urls_too_many_media', 'posts_media_url_too_long', 'users_cover_url_too_long', 'users_avatar_url_too_long', 'match_photos_path_too_long']) {
    assert.equal(limitKind(violation(n)), 'media_refused', n);
  }
  for (const n of ['posts_caption_too_long', 'messages_body_too_long', 'users_cover_url_control_chars', 'posts_some_check']) assert.equal(limitKind(violation(n)), null, n);
});

for (const lang of ['es', 'en']) {
  test(`toUserMessage and limitMessage (${lang})`, () => {
    const { toUserMessage, limitMessage } = errorsFor(lang);
    assert.equal(toUserMessage(RATE, 'errors:app.VOICE_UPLOAD_FAILED'), TEXT[lang][0]);
    assert.equal(limitMessage(RATE), TEXT[lang][0]);
    assert.equal(limitMessage({ code: '23514', message: 'media_source_invalid' }), TEXT[lang][1]);
    assert.equal(limitMessage(new Error('boom')), null);
  });
  test(`Truth or Dare has the same rate limit text (${lang})`, () => assert.equal(json(lang, 'tod').reasons.rate_limit, TEXT[lang][0]));
}

test('every send path asks for the limit text', () => {
  const room = read('screens/chat/ChatRoomScreen.tsx');
  assert.match(room, /limitMessage\(error\) \?\? fallbackMessage/);
  const dm = read('screens/dms/DMChatScreen.tsx');
  assert.match(dm, /limitMessage\(err\) \?\? t\('dmChat\.sendTextError'\)/);
  assert.match(dm, /limitMessage\(err\) \?\? t\('dmChat\.sendPhotoError'\)/);
  assert.match(read('services/tod.ts'), /limitKind\(error\) === 'rate_limit'/);
});

test('a room text that was not sent goes back to the box', () => {
  assert.match(read('components/chat/ChatInput.tsx'), /sent === false\) setText\(\(current\) => current \|\| trimmed\)/);
  assert.match(read('screens/chat/ChatRoomScreen.tsx'), /await handleSendFailure\(sendError, optimisticId\);\n\s*return false;/);
});
