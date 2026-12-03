import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const detail = read('screens/posts/PostDetailScreen.tsx');
const feed = read('screens/feed/FeedScreen.tsx');

test('post and comment menus offer to block, with the same confirmation as the profile', () => {
  assert.equal(detail.match(/detail\.blockUser/g).length, 2);
  assert.match(detail, /block\.title', \{ ns: 'profile', username \}/);
  assert.match(detail, /t\('report\.blockMessage', \{ ns: 'common' \}\)/);
  assert.match(detail, /blockUser\(targetId\)/);
});

test('business posts never offer to block or open the owner', () => {
  assert.match(detail, /!isOwner && !post\.business_id && author\?\.username/);
  assert.match(detail, /disabled=\{Boolean\(post\.business_id\)\}/);
});

test('blocked content leaves the lists without a reload and stays out of the comments', () => {
  assert.match(detail, /rows\.filter\(\(row\) => row\.user_id !== targetId\)/);
  assert.equal(detail.match(/!blockedIds\.has\(row\.user_id\)/g).length, 2);
  assert.match(feed, /subscribeBlockChanges/);
  assert.match(feed, /p\.user_id !== userId/);
});

test('the author in the feed opens their profile', () => {
  assert.match(read('components/feed/PostCard.tsx'), /onOpenAuthor\(post\)/);
  assert.match(feed, /navigate\('UserProfile', \{ userId: post\.user_id \}\)/);
});

test('new strings exist in English and Spanish', () => {
  for (const lang of ['en', 'es']) {
    const json = JSON.parse(read(`i18n/locales/${lang}/feed.json`));
    assert.match(json.detail.blockUser, /@\{\{username\}\}/);
    assert.match(json.post.openProfileA11y, /\{\{name\}\}/);
  }
});
