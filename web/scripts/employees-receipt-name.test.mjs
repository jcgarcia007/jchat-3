// P05D-03 (L4-1): the owner changes an employee's receipt name through owner_set_employee_receipt_name (migration 286), not with
// employees.update (the table only grants UPDATE(status), to the person themself), and a failure is shown in es and en.
// Source-level checks. Run from web/:  node --test scripts/employees-receipt-name.test.mjs

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const page = read('app/dashboard/employees/page.tsx');
const en = JSON.parse(read('messages/en.json'));
const es = JSON.parse(read('messages/es.json'));
const migration = readFileSync(new URL('../../supabase/migrations/286_l4_disputes_grants_supplier_receipt_name.sql', import.meta.url), 'utf8');

test('the page calls the owner function and no longer updates employees.receipt_display_name from the browser', () => {
  assert.match(page, /untypedDb\.rpc\("owner_set_employee_receipt_name", \{\s*p_employee_id: empId,\s*p_name: name,?\s*\}\)/);
  assert.doesNotMatch(page, /\.update\(\{ receipt_display_name/);
});

test('a failed save keeps the editor open and shows the error (no silent failure)', () => {
  assert.match(page, /const saved = await onUpdateReceiptName\(employee\.id, editValue\.trim\(\) \|\| null\);\s*if \(saved\) setEditingName\(false\);/);
  assert.match(page, /return false;/);
  for (const key of ['employeesReceiptNameTooLong', 'employeesReceiptNameInvalid', 'employeesReceiptNameForbidden']) {
    assert.match(page, new RegExp(`t\\("${key}"\\)`), `${key} is used`);
    assert.ok(typeof en.dashboardCommon[key] === 'string' && en.dashboardCommon[key].trim(), `en.${key}`);
    assert.ok(typeof es.dashboardCommon[key] === 'string' && es.dashboardCommon[key].trim(), `es.${key}`);
  }
  assert.match(page, /t\("employeesUpdateError", \{ msg: raw/);
});

test('the inputs and the function share the 40-character limit', () => {
  assert.match(page, /const RECEIPT_NAME_MAX = 40;/);
  assert.equal((page.match(/maxLength=\{RECEIPT_NAME_MAX\}/g) ?? []).length, 2);
  assert.match(migration, /char_length\(v_name\) > 40/);
});

test('the function is owner-only, SECURITY DEFINER with an empty search_path, and closed to anon; the table grants are not widened', () => {
  assert.match(migration, /create or replace function public\.owner_set_employee_receipt_name[\s\S]*?security definer\s+set search_path = ''/);
  assert.match(migration, /revoke all on function public\.owner_set_employee_receipt_name\(uuid, text\) from public, anon;/);
  assert.match(migration, /grant execute on function public\.owner_set_employee_receipt_name\(uuid, text\) to authenticated, service_role;/);
  assert.doesNotMatch(migration, /grant update[^;]*on public\.employees/i);
});
