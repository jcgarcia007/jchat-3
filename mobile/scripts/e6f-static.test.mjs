// E6f: static checks of migration 305 (evidence of the automatic DM photo reports) and of what it must NOT touch.
// Run from mobile/:  node --test scripts/e6f-static.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const sql = read('supabase/migrations/305_auto_report_evidence.sql');
const code = sql.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n');

test('305: only create or replace of the four functions; nothing destructive, no unicode escapes', () => {
  assert.doesNotMatch(code, /\b(drop|truncate)\b/i);
  // the `delete from` statements all live inside the body of retention_purge (unchanged from 272); the migration itself deletes no data
  const outside = code.slice(0, code.indexOf('create or replace function public.retention_purge()'));
  assert.doesNotMatch(outside, /\bdelete\s+from\b/i);
  assert.doesNotMatch(code, /\\u[0-9a-fA-F]{4}/);
  for (const fn of ['dm_photo_set_verdict', 'user_held_evidence', 'chat_media_paths_in_use', 'retention_purge']) {
    assert.match(code, new RegExp(`create or replace function public\\.${fn}\\(`), fn);
  }
  assert.equal((code.match(/create or replace function/g) ?? []).length, 4);
  assert.doesNotMatch(code, /create table|alter table|create trigger|create or replace trigger/i);
});

test('305: the automatic report stores the exact path under media_url, like user reports', () => {
  assert.match(code, /returning sender_id, conversation_id, created_at, media_url into v_sender, v_conv, v_created, v_media/);
  assert.match(code, /'media_url', v_media,\s+'media', 'dm-media \(private bucket; no public URL is stored here\)', 'scores', p_scores/);
  // the invalid-source report (no file in dm-media) is untouched
  assert.match(code, /'cause', 'invalid_media_source'\)/);
});

test('305: the safety net is limited to the reported person\'s own dm-media files in the conversation of an old path-less automatic report', () => {
  assert.match(code, /r\.reported_user_id = p_user[\s\S]{0,200}r\.content_type = 'dm_message'/);
  assert.match(code, /\(r\.snapshot -> 'media'\) is not null/);
  assert.match(code, /join public\.storage_user_object_paths\(p_user\) s on s\.bucket_id = 'dm-media'/);
  assert.match(code, /report_in_hold\(r\.status, r\.reason, r\.resolution, r\.resolved_at, r\.created_at\)/);
  // the existing direct path (snapshot paths) is kept
  assert.match(code, /snapshot ->> 'media_url' as val/);
});

test('305: retention_purge queues the dm-media originals before it deletes the reports, and keeps the report-evidence queue', () => {
  const i = code.indexOf('insert into public.chat_media_purge_queue');
  const j = code.indexOf('insert into public.evidence_purge_queue');
  const k = code.indexOf('delete from public.reports where id = any (v_report_ids)');
  assert.ok(i > 0 && i < k && j > 0 && j < k);
  assert.match(code, /not exists \(select 1 from public\.dm_conversations c where c\.id::text = lower\(r\.snapshot ->> 'conversation_id'\)\)/);
});

test('305: report-evidence stays private and the functions stay service_role only', () => {
  for (const sig of ['user_held_evidence\\(uuid\\)', 'chat_media_paths_in_use\\(text, text\\[\\]\\)', 'retention_purge\\(\\)']) {
    assert.match(code, new RegExp(`revoke all on function public\\.${sig} from public, anon, authenticated`));
    assert.match(code, new RegExp(`grant execute on function public\\.${sig} to service_role`));
  }
  assert.doesNotMatch(code, /report-evidence[\s\S]{0,80}(public\s*=\s*true|grant .* to (anon|authenticated))/i);
});

test('305: no server function and no app/web file changes (delete-account keeps its order: copy 3a before purge 3b)', () => {
  const src = read('supabase/functions/delete-account/index.ts');
  assert.ok(src.indexOf('runEvidenceStep') < src.indexOf('purgeUserObjects(') && src.indexOf('purgeUserObjects(') < src.indexOf('auth.admin.deleteUser'));
  assert.match(src, /if \(!evidence\.ok\) return failure\("evidence_copy_failed"\)/);
});

test('305: the rollback restores the previous bodies (279, 272, 304, 272)', () => {
  const rb = read('supabase/rollbacks/305_auto_report_evidence_rollback.sql');
  assert.doesNotMatch(rb, /v_media/);
  assert.doesNotMatch(rb, /legacy/);
  assert.match(rb, /create or replace function public\.dm_photo_set_verdict/);
  assert.match(rb, /create or replace function public\.retention_purge\(\) returns jsonb/);
  assert.doesNotMatch(rb, /chat_media_purge_queue/);
});
