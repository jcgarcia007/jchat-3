import { test } from 'node:test';
import assert from 'node:assert/strict';
import { webViewNavigation } from '../utils/webViewNavigation.ts';

test('our menu stays in the WebView', () => {
  for (const url of ['https://jchat.cloud/m/bar?app=1', 'https://www.jchat.cloud/m/bar', 'about:blank']) {
    assert.equal(webViewNavigation(url, true), 'load', url);
  }
});

test('https elsewhere and tel, mailto, maps, geo open outside', () => {
  for (const url of ['https://instagram.com/bar', 'https://jchat.cloud.evil.com/', 'tel:+17875550100', 'mailto:a@b.co', 'maps://?q=bar', 'geo:18.4,-66.1', 'TEL:123']) {
    assert.equal(webViewNavigation(url, true), 'external', url);
  }
});

test('everything else is blocked, with or without isTopFrame (Android)', () => {
  for (const url of ['http://jchat.cloud/m/bar', 'http://example.com', 'javascript:alert(1)', 'data:text/html,x', 'file:///etc/hosts', 'intent://x#Intent;end', 'jchat://x', 'sms:123', '/relative', '']) {
    assert.equal(webViewNavigation(url, true), 'block', url);
    assert.equal(webViewNavigation(url), 'block', url);
  }
});

test('sub-frames load only https or about, and never leave the app', () => {
  assert.equal(webViewNavigation('https://js.stripe.com/v3/x', false), 'load');
  assert.equal(webViewNavigation('about:srcdoc', false), 'load');
  assert.equal(webViewNavigation('tel:123', false), 'block');
  assert.equal(webViewNavigation('http://x.com', false), 'block');
});
