// E6h: static checks of the super-admin panel and the Privacy Policy. Run from mobile/:  node --test scripts/e6h-static.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const flat = (path) => read(path).replace(/\s+/g, ' ');
const queue = read('web/components/super-admin/ReportsQueue.tsx');
const review = read('web/components/super-admin/MatchPhotosReview.tsx');
const msg = { es: JSON.parse(read('web/messages/es.json')), en: JSON.parse(read('web/messages/en.json')) };

test('the queue offers adult_nudity only for sexual content, with an explanation', () => {
  assert.match(queue, /ADULT_NUDITY_REASONS = \["sexual_content", "explicit"\]/);
  assert.match(queue, /ADULT_NUDITY_REASONS\.includes\(/);
  assert.match(queue, /t\("adultNudityHint"\)/);
  assert.match(queue, /SENSITIVE_REASONS = \["child_safety", "sexual_content", "explicit", "minor"\]/);
  for (const l of ['es', 'en']) {
    assert.ok(msg[l].reportsAdmin.resolutions.adult_nudity, l);
    assert.match(msg[l].reportsAdmin.adultNudityHint, /7/, l);
  }
});

test('the reviewer picks a coded reason before rejecting', () => {
  for (const code of ['admin_explicit', 'admin_minor', 'admin_blurry', 'admin_not_person', 'admin_other']) {
    assert.ok(review.includes(`"${code}"`), code);
    for (const l of ['es', 'en']) assert.ok(msg[l].superAdmin.alerts[`matchPhotoReason_${code}`], `${l} ${code}`);
  }
  assert.match(review, /disabled=\{[^}]*!reasons\[photo\.id\]/);
  assert.match(review, /matchPhotoRejectedEvidenceToast/);
  for (const l of ['es', 'en']) assert.ok(msg[l].superAdmin.alerts.matchPhotoRejectedEvidenceToast, l);
});

test('Privacy Policy: retention wording agreed for E6h', () => {
  const es = flat('web/content/legal/privacy.es.tsx');
  const en = flat('web/content/legal/privacy.en.tsx');
  assert.ok(es.includes('Reportes de seguridad infantil, de contenido sexual confirmado como infracción o enviados a las autoridades (NCMEC): 2 años desde que se resuelven.'));
  assert.ok(en.includes('Reports about child safety, sexual content confirmed as a violation, or sent to the authorities (NCMEC): 2 years after they are resolved.'));
  assert.ok(es.includes('Cuando alguien reporta un contenido, guardamos en ese momento una copia privada del archivo reportado, aunque luego se borre el original. Si nuestro filtro automático o nuestro equipo rechazan una foto por contenido sexual explícito, no se muestra a nadie, se crea un reporte para nuestro equipo y guardamos una copia privada con él. Si al revisarla resulta ser un desnudo de una persona adulta sin otra infracción, borramos esa copia en 7 días. Las demás copias duran lo mismo que su reporte.'));
  assert.ok(en.includes('When someone reports content, we keep a private copy of the reported file at that moment, even if the original is later deleted. If our automatic filter or our team rejects a photo for explicit sexual content, it is shown to no one, a report is created for our team and we keep a private copy with it. If on review it turns out to be nudity of an adult with no other violation, we delete that copy within 7 days. All other copies are kept as long as their report.'));
  assert.ok(es.includes('15 de diciembre de 2026') && en.includes('December 15, 2026'));
});
