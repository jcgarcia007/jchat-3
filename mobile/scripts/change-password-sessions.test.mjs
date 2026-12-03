import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');

test('changing the password signs out the other sessions, after the change succeeded', () => {
  const src = read('screens/settings/ChangePasswordScreen.tsx');
  const update = src.indexOf('auth.updateUser(');
  const others = src.indexOf("auth.signOut({ scope: 'others' })");
  assert.ok(update > 0 && others > update);
  assert.match(src, /othersSignedOut \? 'changePassword\.successMessage' : 'changePassword\.successOthersFailed'/);
  for (const lang of ['en', 'es']) {
    assert.ok(JSON.parse(read(`i18n/locales/${lang}/settings.json`)).changePassword.successOthersFailed);
  }
});
