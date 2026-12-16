// E6i: two Policy sentences agreed by Juan, the sentences corrected against the server, and the owner panel. Run from mobile/:  node --test scripts/e6i-static.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const flat = (path) => read(path).replace(/\s+/g, ' ');
const es = flat('web/content/legal/privacy.es.tsx');
const en = flat('web/content/legal/privacy.en.tsx');

test('retention sentence for serious reports', () => {
  assert.ok(es.includes('Reportes de seguridad infantil o de contenido sexual, o enviados a las autoridades (NCMEC): 2 años desde que se resuelven, salvo los que se resuelvan como desnudo de una persona adulta sin otra infracción.'));
  assert.ok(en.includes('Reports about child safety or sexual content, or sent to the authorities (NCMEC): 2 years after they are resolved, except those resolved as nudity of an adult with no other violation.'));
});

test('a held Match chat is not promised an automatic deletion the server does not do', () => {
  assert.match(es, /puede quedar guardado hasta que una de las dos personas elimine su cuenta/);
  assert.match(en, /may stay stored until either of the two deletes their account/);
});

test('nothing promises that reports lose the identity held inside their evidence', () => {
  assert.doesNotMatch(es, /reportes que hiciste o recibiste se conservan <strong>sin tu identidad/);
  assert.match(es, /desvinculados de tu cuenta/);
  assert.match(en, /unlinked from your account/);
  assert.doesNotMatch(read('web/content/help/es/users/delete-account.ts'), /regalos y los reportes[^`'"]*sin tu identidad/);
  assert.doesNotMatch(read('web/content/help/en/users/delete-account.ts'), /Gifts and reports[^`'"]*without your identity/);
});

test('owner panel: locked reports show a notice instead of the buttons', () => {
  const msg = { es: JSON.parse(read('web/messages/es.json')), en: JSON.parse(read('web/messages/en.json')) };
  for (const [page, key] of [['match', 'matchPlatformReview'], ['truth-or-dare', 'todPlatformReview']]) {
    const src = read(`web/app/dashboard/${page}/page.tsx`);
    assert.match(src, /rpc\("owner_platform_reports", \{ p_business: bizId \}\)/, page);
    assert.match(src, new RegExp(`platformOnly\\.has\\(r\\.id\\)[\\s\\S]{0,200}t\\("${key}"\\)`), page);
    for (const l of ['es', 'en']) assert.ok(JSON.stringify(msg[l]).includes(`"${key}"`), `${l} ${key}`);
  }
});

test('the mobile app has no owner control over reports', () => {
  for (const f of ['mobile/services/match.ts', 'mobile/services/truthOrDare.ts']) {
    let src = '';
    try { src = read(f); } catch { continue; }
    assert.doesNotMatch(src, /match_resolve_report|tod_resolve_report/);
  }
});
