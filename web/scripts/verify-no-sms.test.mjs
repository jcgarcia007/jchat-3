// Guards for the 2026-10-17 decision "the SMS step leaves v1" (business verification = identity + code/selfie + manual admin
// approval). Source-level checks: the route needs the service-role client and the cookie session, so it is not imported here.
// Run from web/:  node --test scripts/verify-no-sms.test.mjs

import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import test from 'node:test';

const read = (rel) => readFileSync(new URL(`../${rel}`, import.meta.url), 'utf8');
const stripComments = (src) => src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
const page = stripComments(read('app/business/verify/page.tsx')); // the page's header comment explains the removal, so only code is checked

test('the retired /api/verify route is gone (WEB-5): it was dead (410 on every action) and leaked error.message and a 403/404 existence oracle', () => {
  assert.equal(existsSync(new URL('../app/api/verify/route.ts', import.meta.url)), false);
});

test('the owner page has no SMS and no steps, and never calls /api/verify', () => {
  assert.doesNotMatch(page, /Step3SMS|handleSendSMS|send_sms|verify_sms|__dev_code|Dev mode|Phone SMS|Twilio|sms_verified/);
  assert.doesNotMatch(page, /api\/verify/);
  assert.match(page, /tr\("reviewMessage"\)/);
});

test('the new texts exist in es and en, and only the legacy chip labels mention the old steps', () => {
  const en = JSON.parse(read('messages/en.json'));
  const es = JSON.parse(read('messages/es.json'));
  for (const key of ['pageTitle', 'reviewMessage', 'verifiedTitle', 'goToDashboard']) {
    assert.ok(typeof en.businessVerify?.[key] === 'string' && en.businessVerify[key].trim(), `en.businessVerify.${key}`);
    assert.ok(typeof es.businessVerify?.[key] === 'string' && es.businessVerify[key].trim(), `es.businessVerify.${key}`);
  }
  assert.match(en.businessVerify.reviewMessage, /24 hours/);
  assert.match(es.businessVerify.reviewMessage, /24 h/);
  assert.doesNotMatch(JSON.stringify(en.businessVerify) + JSON.stringify(es.businessVerify), /SMS|Twilio|Selfie|Stripe Identity|Step|Paso/i);
  assert.match(en.superAdmin.verification.stepSmsLabel, /legacy/i);
  assert.match(es.superAdmin.verification.stepSmsLabel, /heredado/i);
  assert.match(en.superAdmin.verification.stepIdentityLabel, /legacy/i);
  assert.match(es.superAdmin.verification.stepSelfieLabel, /heredado/i);
});
