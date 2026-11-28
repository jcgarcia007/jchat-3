// Lote H (A2): the app never reads `businesses` with select('*') or a `businesses(*)` embed: the server grants anon SELECT by column,
// so a wildcard read would stop working (and would ask for columns nobody needs). Run from mobile/:  node --test scripts/businesses-explicit-columns.test.mjs
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const SKIP = new Set(['node_modules', 'scripts', 'ios', 'android', '.expo', 'dist', 'web-build']);

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    if (SKIP.has(name) || name.startsWith('.')) continue;
    const full = join(dir, name);
    if (statSync(full).isDirectory()) walk(full, out);
    else if (/\.(ts|tsx)$/.test(name)) out.push(full);
  }
  return out;
}

test("no .from('businesses') read selects '*'", () => {
  const offenders = [];
  for (const file of walk(root)) {
    const src = readFileSync(file, 'utf8');
    const re = /\.from\((['"])businesses\1\)\s*\.select\(\s*(['"`])([^'"`]*)\2/g;
    for (let m; (m = re.exec(src)); ) {
      if (/(^|[\s,(])\*($|[\s,)])/.test(m[3])) offenders.push(`${file.replace(root, '')}: ${m[3]}`);
    }
  }
  assert.deepEqual(offenders, []);
});

test('no embed pulls every column of businesses (businesses(*) / business:businesses(*))', () => {
  const offenders = [];
  for (const file of walk(root)) {
    const src = readFileSync(file, 'utf8');
    if (/businesses(?:![\w]+)?\s*\(\s*\*\s*\)/.test(src)) offenders.push(file.replace(root, ''));
  }
  assert.deepEqual(offenders, []);
});

test('the one read the web build of the app can make without a session asks only for slug-filtered menu fields', () => {
  const src = readFileSync(join(root, 'screens/web/WebNoVenueScreen.tsx'), 'utf8');
  assert.match(src, /\.from\('businesses'\)\.select\('menu_mode, external_menu_url'\)\.eq\('slug'/);
});
