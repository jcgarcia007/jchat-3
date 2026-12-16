// E6g: static checks of migration 306 and of the server code that goes with it. Run from mobile/:  node --test scripts/e6g-static.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const code = read('supabase/migrations/306_evidence_copy_on_report.sql').split('\n').filter((l) => !l.trim().startsWith('--')).join('\n');

test('306: nothing destructive, idempotent forms, no unicode escapes', () => {
  assert.doesNotMatch(code, /\b(drop|truncate)\b/i);
  assert.doesNotMatch(code, /cron\.unschedule|alter column|drop column/i);
  assert.doesNotMatch(code, /\\u[0-9a-fA-F]{4}/);
  assert.doesNotMatch(code, /create function|create trigger /i);
  assert.match(code, /create table if not exists public\.evidence_copy_queue/);
});

test('306: creating a report never fails because of the evidence queue', () => {
  const fn = code.slice(code.indexOf('function public.reports_enqueue_evidence'), code.indexOf('create or replace trigger trg_reports_enqueue_evidence'));
  assert.equal((fn.match(/exception when (query_canceled or )?others then/g) ?? []).length, 2);
});

test('306: the queue is service_role only and the delete block is restrictive, outside the exposed schema', () => {
  assert.match(code, /revoke all on table public\.evidence_copy_queue from public, anon, authenticated/);
  assert.match(code, /create or replace function private\.evidence_pending/);
  assert.equal((code.match(/as restrictive for (delete|update) to authenticated/g) ?? []).length, 2);
});

test('306: the explicit Match photo is kept until copied; other rejections are removed as before', () => {
  const fn = read('supabase/functions/moderate-match-photo/index.ts');
  assert.match(fn, /decision\.status === "rejected" && decision\.reason !== "auto_explicit"/);
  assert.match(read('supabase/functions/_shared/reportEvidence.ts'), /"match-photos"/);
});

test('306: evidence-copy is registered without JWT and checks the push secret', () => {
  assert.match(read('supabase/config.toml'), /\[functions\.evidence-copy\]\nverify_jwt = false/);
  assert.match(read('supabase/functions/evidence-copy/handler.ts'), /safeEqual\(req\.headers\.get\("x-push-secret"\)/);
});
