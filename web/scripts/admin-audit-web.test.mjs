// L4-2: the web side of the admin audit trail. Run from web/:  node --test scripts/admin-audit-web.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');

test('promo codes are deleted through admin_delete_promo_code, never with a direct DELETE from the browser', () => {
  const src = read('app/super-admin/promo-codes/page.tsx');
  assert.match(src, /rpc\("admin_delete_promo_code",\s*\{\s*p_id:/);
  assert.doesNotMatch(src, /from\("promo_codes"\)\s*\.delete\(/);
});

test('removing a rejected match photo leaves a security_logs row written by the server, after the removal', () => {
  const src = read('app/api/super-admin/match-photos/remove/route.ts');
  assert.match(src, /from\("security_logs"\)\.insert\(/);
  assert.match(src, /actor_id:\s*user\.id/);
  assert.match(src, /target_type:\s*"match_photo"/);
  assert.ok(src.indexOf('.remove([photo.path') < src.indexOf('from("security_logs")'));
});

test('the web never writes security_logs from the browser', () => {
  for (const f of ['app/super-admin/promo-codes/page.tsx', 'app/super-admin/afiliados/page.tsx', 'components/super-admin/MatchPhotosReview.tsx', 'components/super-admin/UnbanEmail.tsx']) {
    assert.doesNotMatch(read(f), /security_logs/, f);
  }
});

test('assign-supplier error is translated (es/en) and no longer hard-coded English', () => {
  const src = read('app/dashboard/inventory/page.tsx');
  assert.doesNotMatch(src, /"Error assigning supplier"/);
  assert.match(src, /inventoryAssignSupplierFailedError/);
  for (const l of ['es', 'en']) {
    const m = JSON.parse(read(`messages/${l}.json`));
    assert.ok(m.dashboardCommon.inventoryAssignSupplierFailedError.includes('{msg}'), l);
  }
});
