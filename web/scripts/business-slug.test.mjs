// Unit tests for lib/businessSlug.ts (the slug a new business gets: always a valid host label). Run from web/:
//   node --test scripts/business-slug.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'business-slug-'));
for (const name of ['venueHost', 'businessSlug']) {
  const src = readFileSync(new URL(`../lib/${name}.ts`, import.meta.url), 'utf8');
  const out = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText
    .replace(/from (["'])@\/lib\/(\w+)\1/g, 'from "./$2.mjs"');
  writeFileSync(join(dir, `${name}.mjs`), out);
}
const { businessSlug, businessSlugBase, newSlugSuffix } = await import(pathToFileURL(join(dir, 'businessSlug.mjs')).href);
const { VENUE_LABEL_PATTERN } = await import(pathToFileURL(join(dir, 'venueHost.mjs')).href);

const NAMES = [
  'Bar XZX', 'Café Ñandú', 'La Casa de Mamá', '  spaced   out  ', 'UPPER CASE', "O'Malley's Pub", 'Taquería #1 — "El Güero"',
  '日本料理', '🍕🍕🍕', 'مطعم', '???', '---', '', '   ', 'a', '9', 'x'.repeat(200), 'ab-'.repeat(40), 'Ünïcödé Bàr', 'ΑΒΓ bar', '-bar-', 'bar😀bar', 'evil.com#', 'www', 'admin',
];

test('every name gives a valid host label (the database rule)', () => {
  for (const name of NAMES) {
    for (const suffix of ['ab12', 'zzzz', '0000', undefined]) {
      const slug = businessSlug(name, suffix);
      assert.match(slug, VENUE_LABEL_PATTERN, JSON.stringify([name.slice(0, 20), suffix, slug]));
      assert.ok(slug.length <= 63, `${slug.length}`);
    }
  }
});

test('readable examples', () => {
  assert.equal(businessSlug('Bar XZX', 'ab12'), 'bar-xzx-ab12');
  assert.equal(businessSlug('Café Ñandú', 'ab12'), 'cafe-nandu-ab12');
  assert.equal(businessSlug("O'Malley's Pub", 'ab12'), 'o-malley-s-pub-ab12');
  assert.equal(businessSlug('  spaced   out  ', 'ab12'), 'spaced-out-ab12');
});

test('a name with nothing usable falls back to "negocio", never a leading hyphen', () => {
  for (const name of ['日本料理', '🍕🍕🍕', 'مطعم', '???', '---', '', '   ']) {
    assert.equal(businessSlugBase(name), 'negocio', JSON.stringify(name));
    assert.equal(businessSlug(name, 'ab12'), 'negocio-ab12');
  }
});

test('a long name is cut so name + suffix stays under 63 and the cut never leaves a hyphen before the suffix', () => {
  assert.ok(businessSlug('x'.repeat(200), 'ab12').length <= 45);
  const cut = businessSlugBase('a'.repeat(39) + '-bbbb');
  assert.equal(cut, 'a'.repeat(39));
  assert.doesNotMatch(businessSlug('ab-'.repeat(40), 'ab12'), /--/);
});

test('the suffix is four lowercase letters/digits, whatever Math.random returns', () => {
  for (const r of [0, 0.5, 0.999999, 1e-9, 0.123456789]) {
    assert.match(newSlugSuffix(() => r), /^[a-z0-9]{4}$/, String(r));
  }
  assert.match(newSlugSuffix(), /^[a-z0-9]{4}$/);
  assert.equal(businessSlug('Bar', 'A!'), 'bar-a000');
});

test('a bare reserved name can never come out (the suffix is always there)', () => {
  assert.equal(businessSlug('www', 'ab12'), 'www-ab12');
  assert.equal(businessSlug('admin', 'ab12'), 'admin-ab12');
});
