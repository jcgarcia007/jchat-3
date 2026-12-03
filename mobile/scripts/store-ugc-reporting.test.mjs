// Apple 1.2 / Google UGC: Truth or Dare results must be reportable (and their author blockable) from a visible control,
// with the same report sheet as the chat. Static check of the sources + the 250 draft migration.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (p) => readFileSync(join(root, p), 'utf8');
const json = (p) => JSON.parse(read(p));

// Stories are not part of 1.0: the app must not offer them anywhere (the server objects stay until a later clean-up).
test('the app has no stories: no screen, component, service, report type or text', () => {
  for (const p of ['mobile/services/stories.ts', 'mobile/components/stories', 'mobile/screens/stories']) assert.ok(!existsSync(join(root, p)), p);
  assert.doesNotMatch(read('mobile/utils/reportReasons.ts'), /'story'/);
  assert.doesNotMatch(read('mobile/screens/feed/FeedScreen.tsx'), /Stor(y|ies)/);
  assert.doesNotMatch(read('mobile/screens/settings/PrivacyScreen.tsx'), /Stories/);
  for (const lang of ['en', 'es']) {
    assert.deepEqual(Object.keys(json(`mobile/i18n/locales/${lang}/feed.json`)).filter((k) => /stor/i.test(k)), []);
    assert.deepEqual(Object.keys(json(`mobile/i18n/locales/${lang}/settings.json`).privacy).filter((k) => /stor/i.test(k)), []);
  }
});

test('the Truth or Dare result has a visible Report that opens the chat message sheet (report / block)', () => {
  assert.match(read('mobile/components/games/TodDrawResult.tsx'), /!isOwn && onReport/);
  assert.match(read('mobile/components/chat/MessageBubble.tsx'), /onReportMessage=\{isOwn \? undefined : onLongPressMessage\}/);
});

test('texts exist in en and es', () => {
  for (const lang of ['en', 'es']) {
    const r = json(`mobile/i18n/locales/${lang}/tod.json`).result;
    assert.ok(r.report && r.reportA11y, `${lang} tod result.report`);
  }
});

test('draft migration 250 reports and hides stories, keeps 248\'s story visibility and is not destructive', () => {
  const sql = read('supabase/migrations/250_story_reports.sql');
  assert.match(sql, /add column if not exists hidden_at/);
  assert.match(sql, /'dm_message','story'/);
  assert.match(sql, /update public\.stories set hidden_at/);
  assert.match(sql, /alter policy stories_read on public\.stories using \([\s\S]*hidden_at is null[\s\S]*is_blocked[\s\S]*is_private_account[\s\S]*public\.follows/);
  assert.doesNotMatch(sql, /^\s*(drop|truncate|delete)\b/im);
});
