// Apple 1.2 (R-4): a review is user content and must be reportable through the same path as the rest (report_content + ReportReasonSheet),
// never by updating `reviews` from the client, and never your own. Static checks of the sources.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (p) => readFileSync(join(root, p), 'utf8');
const json = (p) => JSON.parse(read(p));
const list = () => read('mobile/components/reviews/ReviewList.tsx');

test('review is a report content type in the app and in the web copy', () => {
  for (const p of ['mobile/utils/reportReasons.ts', 'web/lib/reportReasons.ts']) assert.match(read(p), /type ReportContentType =[^;]*'review'/, p);
});

test('the client never updates reviews.status: reportReview is gone', () => {
  const service = read('mobile/services/reviews.ts');
  assert.doesNotMatch(service, /reportReview/);
  assert.doesNotMatch(service, /update\(\{\s*status/);
  assert.doesNotMatch(list(), /reportReview/);
});

test('the flag opens the shared report sheet, and the review leaves the reporter list once sent', () => {
  assert.match(list(), /<ReportReasonSheet[\s\S]*contentType="review"[\s\S]*onReported=/);
  assert.match(read('mobile/components/report/ReportReasonSheet.tsx'), /await reportContent\([^)]*\);\s*setPhase\('sent'\);\s*onReported\?\.\(\);/);
});

test('your own review has no report button', () => {
  assert.match(list(), /review\.user_id === user\?\.id|item\.user_id === user\?\.id/);
  assert.match(list(), /onReport \? \(\s*<Pressable/);
});

test('no orphan report texts left, en and es have the same reviewList keys', () => {
  const [en, es] = ['en', 'es'].map((l) => Object.keys(json(`mobile/i18n/locales/${l}/reviews.json`).reviewList).sort());
  assert.deepEqual(en, es);
  for (const k of ['reportConfirmTitle', 'reportConfirmMessage', 'reportConfirmAction', 'reportError', 'errorAlertTitle']) assert.ok(!en.includes(k), k);
});

test('the super admin queue can hide a review and shows its stars and venue response', () => {
  const q = read('web/components/super-admin/ReportsQueue.tsx');
  assert.match(q, /HIDEABLE = \[[^\]]*"review"/);
  assert.match(q, /snapshot\?\.rating/);
  for (const l of ['en', 'es']) {
    const r = json(`web/messages/${l}.json`).reportsAdmin;
    assert.ok(r.reviewStars && r.reviewResponse, l);
  }
});
