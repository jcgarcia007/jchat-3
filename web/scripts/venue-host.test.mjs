// Unit tests for lib/venueHost.ts (the https://<label>.jchat.cloud host of a venue, label validated). Run from web/:
//   node --test scripts/venue-host.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'venue-host-'));
const file = join(dir, 'venueHost.mjs');
writeFileSync(file, ts.transpileModule(readFileSync(new URL('../lib/venueHost.ts', import.meta.url), 'utf8'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
const { venueHostUrl, venueLabel, VENUE_LABEL_PATTERN } = await import(pathToFileURL(file).href);

test('valid labels give the venue host', () => {
  for (const label of ['bar-xzx-omd2', 'a', '9', 'bar', 'a-b', 'a--b', 'x'.repeat(63), 'abc123']) {
    assert.equal(venueHostUrl(null, label), `https://${label}.jchat.cloud`, label);
  }
});

test('subdomain wins over slug, empty subdomain falls back to slug', () => {
  assert.equal(venueHostUrl('casa', 'bar-1'), 'https://casa.jchat.cloud');
  assert.equal(venueHostUrl('', 'bar-1'), 'https://bar-1.jchat.cloud');
  assert.equal(venueHostUrl(null, 'bar-1'), 'https://bar-1.jchat.cloud');
  assert.equal(venueHostUrl(undefined, 'bar-1'), 'https://bar-1.jchat.cloud');
});

test('a bad subdomain is not rescued by the slug (no silent switch of host)', () => {
  assert.equal(venueHostUrl('evil.com#', 'bar-1'), null);
});

test('labels that could point somewhere else are refused', () => {
  for (const bad of ['evil.com#', 'evil.com/', 'a.b', 'a/b', 'a@b', 'user@evil.com', 'evil.com?x', 'a b', 'a\nb', 'a\\b', 'a:443', 'a%2e', 'ñandú', 'bar😀']) {
    assert.equal(venueHostUrl(null, bad), null, JSON.stringify(bad));
  }
});

test('uppercase, empty, null, too long and hyphen at the edges are refused', () => {
  for (const bad of ['Bar', 'BAR-1', '', null, undefined, 'x'.repeat(64), '-bar', 'bar-', '-', '--']) {
    assert.equal(venueHostUrl(bad, bad), null, JSON.stringify(bad));
  }
  assert.equal(venueLabel(null, null), null);
});

test('the regex is the one documented for the DB CHECK', () => {
  assert.equal(VENUE_LABEL_PATTERN.source, '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');
});
