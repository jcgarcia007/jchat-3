// Tests for lib/saveError.ts (saveErrorText) and lib/menuSave.ts. Run from web/:  node --test scripts/menu-save.test.mjs
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'menu-save-'));
async function load(rel, name) {
  const out = join(dir, name);
  writeFileSync(out, ts.transpileModule(readFileSync(new URL(rel, import.meta.url), 'utf8'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
  return import(pathToFileURL(out).href);
}
const { saveErrorText } = await load('../lib/saveError.ts', 'saveError.mjs');
const { OPTIONAL_ITEM_COLUMNS, isPermissionDenied, withoutOptionalColumns, staffNoteRow, withStaffNotes } = await load('../lib/menuSave.ts', 'menuSave.mjs');

// What PostgREST really returned on 2026-12-11 (a plain object, NOT an Error).
const postgrest403 = { code: '42501', details: null, hint: 'Grant the required privileges to the current role with: GRANT UPDATE ON public.menu_items TO authenticated;', message: 'permission denied for table menu_items' };

test('a PostgREST error object reads as its message, never [object Object]', () => {
  const text = saveErrorText(postgrest403);
  assert.equal(text, 'permission denied for table menu_items (42501)');
  assert.ok(!text.includes('[object Object]'));
  assert.notEqual(String(postgrest403), text); // the old code path
});

test('Error, string and odd values all give readable text', () => {
  assert.equal(saveErrorText(new Error('boom')), 'boom');
  assert.equal(saveErrorText('plain'), 'plain');
  assert.equal(saveErrorText({ details: 'only details' }), 'only details');
  assert.equal(saveErrorText({ code: 'PGRST116' }), 'PGRST116');
  for (const v of [null, undefined, {}, 42, []]) assert.ok(!saveErrorText(v).includes('[object'));
});

test('permission denied is recognised from code, status or text', () => {
  assert.equal(isPermissionDenied(postgrest403), true);
  assert.equal(isPermissionDenied({ status: 403 }), true);
  assert.equal(isPermissionDenied(new Error('permission denied for table x')), true);
  assert.equal(isPermissionDenied({ code: '23505', message: 'duplicate key' }), false);
  assert.equal(isPermissionDenied(null), false);
});

test('the optional columns are the two bilingual ones (staff notes no longer travel in menu_items: 294)', () => {
  assert.deepEqual([...OPTIONAL_ITEM_COLUMNS].sort(), ['description_alt', 'name_alt']);
});

test('staff notes: row to upsert, or null when both are empty (delete)', () => {
  assert.deepEqual(staffNoteRow('i', 'b', ' a ', ''), { menu_item_id: 'i', business_id: 'b', staff_details: 'a', staff_details_alt: null });
  assert.deepEqual(staffNoteRow('i', 'b', '', 'x'), { menu_item_id: 'i', business_id: 'b', staff_details: null, staff_details_alt: 'x' });
  assert.equal(staffNoteRow('i', 'b', '  ', ''), null);
});

test('staff notes are joined onto the items; an item without a row keeps what it already had', () => {
  const items = [{ id: '1', staff_details: null, staff_details_alt: null }, { id: '2', staff_details: 'old column', staff_details_alt: null }];
  const merged = withStaffNotes(items, [{ menu_item_id: '1', staff_details: 'n', staff_details_alt: 'm' }]);
  assert.deepEqual(merged, [{ id: '1', staff_details: 'n', staff_details_alt: 'm' }, { id: '2', staff_details: 'old column', staff_details_alt: null }]);
});

test('the editor reads and writes notes in menu_item_staff_notes and never sends them to menu_items', () => {
  const page = readFileSync(new URL('../app/dashboard/menu/page.tsx', import.meta.url), 'utf8');
  assert.match(page, /from\("menu_item_staff_notes"\)\s*\.select\(/);
  assert.match(page, /from\("menu_item_staff_notes"\)\s*\.upsert\(/);
  assert.match(page, /from\("menu_item_staff_notes"\)\s*\.delete\(\)/);
  assert.match(page, /const \{ staff_details, staff_details_alt, \.\.\.itemPayload \} = payload;/);
});

test('the retry payload keeps the core product and drops only the optional columns', () => {
  const payload = { name: 'Nachos', price_cents: 900, photo_url: 'u', station: 'bar', name_alt: 'a', description_alt: 'b' };
  const core = withoutOptionalColumns(payload);
  assert.deepEqual(core, { name: 'Nachos', price_cents: 900, photo_url: 'u', station: 'bar' });
  assert.equal(payload.name_alt, 'a'); // input untouched
});

test('the menu panel uses saveErrorText and never the [object Object] pattern', () => {
  for (const f of ['../app/dashboard/menu/page.tsx', '../app/dashboard/menu/assistant/page.tsx']) {
    const src = readFileSync(new URL(f, import.meta.url), 'utf8');
    assert.ok(!/instanceof Error \? [\w.]+\.message : String\(/.test(src), `${f} still has the old pattern`);
    assert.match(src, /saveErrorText/);
  }
  const page = readFileSync(new URL('../app/dashboard/menu/page.tsx', import.meta.url), 'utf8');
  assert.match(page, /withoutOptionalColumns\(dbPayload\)/);
  assert.match(page, /const failed = results\.find/); // reorder checks { error }
});

test('every column the editor sends on UPDATE is covered by a migration grant', () => {
  const page = readFileSync(new URL('../app/dashboard/menu/page.tsx', import.meta.url), 'utf8');
  const block = page.slice(page.indexOf('const payload = {\n        category_id: activeItemEdit.categoryId'), page.indexOf('if (!isSupabaseConfigured) {\n        const demoPayload'));
  const sent = [...block.matchAll(/^\s{8}([a-z_]+):/gm)].map((m) => m[1]);
  assert.ok(sent.includes('name_alt') && sent.length > 15, `parsed ${sent.length} columns`);
  // staff notes are stripped from the menu_items payload before it is sent (they go to menu_item_staff_notes)
  for (const c of ['staff_details', 'staff_details_alt']) sent.splice(sent.indexOf(c), 1);
  const sql = ['095_menu_update_allowlists.sql', '132_menu_item_par_level.sql', '154_grant_new_menu_item_columns.sql', '286_l4_disputes_grants_supplier_receipt_name.sql', '292_menu_items_owner_update_grants.sql']
    .map((f) => { for (const d of ['migrations', 'migrations_archive']) { try { return readFileSync(new URL(`../../supabase/${d}/${f}`, import.meta.url), 'utf8'); } catch { /* next */ } } return ''; }).join('\n');
  const granted = new Set([...sql.matchAll(/grant update\s*\(([^)]*)\)\s*on public\.menu_items/gi)].flatMap((m) => m[1].split(',').map((c) => c.trim())));
  // 154 is applied in production but is not in the repo (it was applied by hand): list what it granted so the check still means something.
  for (const c of ['images', 'station', 'sla']) granted.add(c);
  const missing = sent.filter((c) => !granted.has(c));
  assert.deepEqual(missing, [], `columns sent by the editor with no UPDATE grant: ${missing.join(', ')}`);
});
