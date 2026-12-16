// E6e: static checks — game messages in the owner's live chat and in the reports queue, DM files of a deleted conversation (migration 304),
// and the Match profile/photos paragraph of the Privacy Policy.
// Run from mobile/:  node --test scripts/e6e-static.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../../${path}`, import.meta.url), 'utf8');
const webJson = (lang) => JSON.parse(read(`web/messages/${lang}.json`));

// ── Part A: live chat and reports queue ──────────────────────────────────────────────────────────────────────
test('A: LiveChat asks for type and only the two metadata keys it needs, and labels game messages with translated text', () => {
  const src = read('web/components/dashboard/LiveChat.tsx');
  assert.match(src, /\.select\("id, user_id, body, type, meta_category:metadata->>category, meta_kind:metadata->>kind, created_at, is_system"\)/);
  assert.doesNotMatch(src, /\.select\([^)]*\bmetadata\b(?!->>)[^)]*\)/, 'the whole metadata jsonb is not requested');
  assert.match(src, /type === "tod_round"/);
  assert.match(src, /type === "tod_draw"/);
  assert.match(src, /t\("liveChatTodRoundCategory"/);
  assert.match(src, /t\(`todDrawKind_\$\{m\.meta_kind\}`\)/);
  // The stored body of a round ("Truth or Dare") is never what is shown for a game message.
  assert.match(src, /bodyOf\(m\)/);
  assert.doesNotMatch(src, /\{m\.body\}/, 'no bubble prints the raw body any more');
  assert.match(src, /type === "photo"[\s\S]*liveChatPhoto/);
  assert.match(src, /type === "voice"[\s\S]*liveChatVoice/);
});

test('A: the live chat labels exist in ES and EN and the game name comes from the existing todTitle-family keys', () => {
  const keys = ['liveChatTodRound', 'liveChatTodRoundCategory', 'liveChatTodDraw', 'liveChatTodDrawKind', 'liveChatPhoto', 'liveChatVoice', 'liveChatNoText'];
  for (const lang of ['es', 'en']) {
    const ns = webJson(lang).dashboardCommon;
    for (const k of keys) assert.ok(typeof ns[k] === 'string' && ns[k].length > 0, `${lang}.${k}`);
    for (const k of ['todCategory_classic', 'todCategory_party', 'todCategory_laughs', 'todCategory_confessions', 'todCategory_talent', 'todDrawKind_truth', 'todDrawKind_dare']) {
      assert.ok(typeof ns[k] === 'string', `${lang}.${k}`);
    }
    assert.match(ns.liveChatTodRoundCategory, /\{category\}/);
    assert.match(ns.liveChatTodDrawKind, /\{kind\}/);
  }
  assert.match(webJson('es').dashboardCommon.liveChatTodRound, /Verdad o Reto/);
  assert.match(webJson('en').dashboardCommon.liveChatTodRound, /Truth or Dare/);
});

test('A: ReportsQueue shows a label for tod_* snapshots and never touches the snapshot (it is evidence)', () => {
  const src = read('web/components/super-admin/ReportsQueue.tsx');
  assert.match(src, /snapType === "tod_round" \? t\("todSnapshotRound"\) : snapType === "tod_draw" \? t\("todSnapshotDraw"\)/);
  assert.match(src, /todLabel &&/);
  assert.doesNotMatch(src, /snapshot\s*=[^=>]/, 'no assignment to a snapshot');
  assert.doesNotMatch(src, /update\([^)]*snapshot/, 'no update of the snapshot');
  for (const lang of ['es', 'en']) {
    const ns = webJson(lang).reportsAdmin;
    assert.ok(ns.todSnapshotRound && ns.todSnapshotDraw, `${lang} reportsAdmin tod labels`);
  }
});

// ── Part B: DM files of a deleted conversation ───────────────────────────────────────────────────────────────
test('B: migration 304 queues the files of a deleted conversation, never fails the delete, and stays idempotent and non destructive', () => {
  const sql = read('supabase/migrations/304_dm_media_purge_on_conversation_delete.sql');
  const code = sql.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n');
  assert.match(code, /create or replace trigger dm_conversations_enqueue_media\s+after delete on public\.dm_conversations\s+for each row/);
  assert.match(code, /insert into public\.chat_media_purge_queue \(bucket, path\)/);
  assert.match(code, /o\.bucket_id = 'dm-media'/);
  assert.match(code, /on conflict \(bucket, path\) do nothing/);
  assert.match(code, /exception when others then[\s\S]*raise warning/, 'a failed queueing is a warning, never an error');
  assert.match(code, /security definer set search_path = public, storage/);
  assert.match(code, /revoke all on function public\.dm_conversations_enqueue_media\(\) from public, anon, authenticated/);
  // chat_media_paths_in_use knows dm-media (live message photo/voice) and keeps the report-in-hold rule for every bucket.
  assert.match(code, /m\.media_url from public\.dm_messages m where p_bucket = 'dm-media'/);
  assert.match(code, /m\.voice_url from public\.dm_messages m where p_bucket = 'dm-media'/);
  assert.match(code, /report_in_hold\(r\.status, r\.reason, r\.resolution, r\.resolved_at, r\.created_at\)/);
  // CLAUDE.md: no DROP / DELETE / TRUNCATE in a normal migration, and no unicode escapes in regular expressions.
  assert.doesNotMatch(code, /\b(drop|truncate)\b/i);
  assert.doesNotMatch(code, /\bdelete\s+from\b/i);
  assert.doesNotMatch(code, /\\u[0-9a-fA-F]{4}/);
  assert.doesNotMatch(code, /storage\.objects[\s\S]{0,40}\bdelete\b/i, 'the database never deletes from storage.objects (Supabase blocks it); the edge function uses the Storage API');
});

test('B: the rollback restores chat_media_paths_in_use to the 278 body and drops the trigger', () => {
  const rb = read('supabase/rollbacks/304_dm_media_purge_on_conversation_delete_rollback.sql');
  assert.match(rb, /drop trigger if exists dm_conversations_enqueue_media/);
  assert.match(rb, /drop function if exists public\.dm_conversations_enqueue_media\(\)/);
  assert.doesNotMatch(rb.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n'), /dm_messages/);
});

test('B: chat-media-purge accepts dm-media {conversation}/{uploader}/{file} and still checks "in use" before removing', () => {
  const h = read('supabase/functions/chat-media-purge/handler.ts');
  assert.match(h, /CHAT_MEDIA_BUCKETS = \["post-media", "voice-notes", "dm-media", "match-photos"\]/); // match-photos: E6h (307)
  assert.match(h, /DM_PATH_RE = new RegExp\(`\^\$\{UID\}\/\$\{UID\}\/\.\+\$`, "i"\)/);
  assert.match(h, /if \(bucket === "dm-media"\) return DM_PATH_RE\.test\(path\)/);
  // the order that matters: ask what is in use, only then remove
  assert.ok(h.indexOf('deps.inUse(bucket') < h.indexOf('deps.remove(bucket'));
});

test('B: delete-account is untouched by this change (the fix lives in the database)', () => {
  const src = read('supabase/functions/delete-account/index.ts');
  assert.match(src, /purgeUserObjects\(admin as unknown as PurgeAdmin, userId\)/);
  assert.match(src, /copyHeldEvidence\(buildEvidenceDeps\(admin\), userId\)/);
  assert.match(src, /revokeAppleOnDelete\(/);
  assert.ok(src.indexOf('copyHeldEvidence') < src.indexOf('purgeUserObjects(') && src.indexOf('purgeUserObjects(') < src.indexOf('auth.admin.deleteUser'));
});

// ── Part C: Privacy Policy ───────────────────────────────────────────────────────────────────────────────────
test('C: the Policy says what is kept of the Match profile and photos, where to delete them, and that deleting the account deletes everything', () => {
  const es = read('web/content/legal/privacy.es.tsx').replace(/\s+/g, ' ');
  const en = read('web/content/legal/privacy.en.tsx').replace(/\s+/g, ' ');
  assert.match(es, /<strong>Perfil y fotos de Match\.<\/strong> Tu perfil de Match y sus fotos se conservan mientras tu cuenta esté activa, para que no tengas que crearlos en cada local\. Puedes borrar tus fotos en cualquier momento desde Ajustes → Mi perfil de Match, y todo se borra al eliminar tu cuenta\./);
  assert.match(en, /<strong>Match profile and photos\.<\/strong> Your Match profile and its photos are kept while your account is active, so you don&apos;t have to set them up at every venue\. You can delete your photos at any time from Settings → My Match profile, and everything is deleted when you delete your account\./);
  // it comes after "Match y sus chats" and before the general retention paragraph
  assert.ok(es.indexOf('Match y sus chats') < es.indexOf('Perfil y fotos de Match') && es.indexOf('Perfil y fotos de Match') < es.indexOf('Conservamos tu información mientras'));
  assert.ok(en.indexOf('Match and its chats') < en.indexOf('Match profile and photos') && en.indexOf('Match profile and photos') < en.indexOf('We keep your information while'));
  // the path named in the Policy is the real one in the app
  const settingsEs = JSON.parse(readFileSync(new URL('../i18n/locales/es/settings.json', import.meta.url), 'utf8'));
  const settingsEn = JSON.parse(readFileSync(new URL('../i18n/locales/en/settings.json', import.meta.url), 'utf8'));
  assert.equal(settingsEs.main.matchProfile, 'Mi perfil de Match');
  assert.equal(settingsEn.main.matchProfile, 'My Match profile');
});

test('C: the Policy keeps naming Google Cloud Vision for Match photos, and the terms version and the update date did not move', () => {
  const es = read('web/content/legal/privacy.es.tsx');
  assert.match(es, /Google Cloud Vision<\/strong> — revisión de seguridad de las fotos que envías en Match/);
  assert.match(es, /15 de diciembre de 2026/);
  assert.match(read('web/content/legal/privacy.en.tsx'), /December 15, 2026|15 December 2026/);
});
