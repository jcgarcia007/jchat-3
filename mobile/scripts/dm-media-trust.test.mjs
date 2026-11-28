// Lote H (MOB-2): a DM photo is only loaded when its media_url is a dm-media path / this project's Storage URL.
// Run from mobile/:  node --test scripts/dm-media-trust.test.mjs
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'dm-media-'));
const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');
writeFileSync(join(dir, 'm.mjs'), ts.transpileModule(read('utils/dmMedia.ts'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
const { isDmMediaRef } = await import(pathToFileURL(join(dir, 'm.mjs')).href);

const PROJECT = 'https://abcd1234.supabase.co';
const CONV = '11111111-1111-4111-8111-111111111111';
const ME = '22222222-2222-4222-8222-222222222222';
const OTHER = '33333333-3333-4333-8333-333333333333';
const path = `${CONV}/${ME}/1700000000_ab12cd.jpg`;

test('the stored path of this conversation, in the sender folder, is accepted', () => {
  assert.equal(isDmMediaRef(path, PROJECT), true);
  assert.equal(isDmMediaRef(path, PROJECT, { conversationId: CONV }), true);
  assert.equal(isDmMediaRef(path, PROJECT, { conversationId: CONV, senderId: ME }), true);
  assert.equal(isDmMediaRef(path.toUpperCase().replace('.JPG', '.jpg'), PROJECT, { conversationId: CONV, senderId: ME }), true);
});

test('a path of another conversation or another author is refused', () => {
  assert.equal(isDmMediaRef(path, PROJECT, { conversationId: OTHER }), false);
  assert.equal(isDmMediaRef(path, PROJECT, { conversationId: CONV, senderId: OTHER }), false);
});

test('this project Storage URL of dm-media is accepted (public / sign / authenticated), also with a signature query', () => {
  for (const kind of ['public', 'sign', 'authenticated']) {
    assert.equal(isDmMediaRef(`${PROJECT}/storage/v1/object/${kind}/dm-media/${path}`, PROJECT, { conversationId: CONV }), true);
  }
  assert.equal(isDmMediaRef(`${PROJECT}/storage/v1/object/sign/dm-media/${path}?token=abc`, PROJECT, { conversationId: CONV }), true);
});

test('any other host, scheme or bucket is refused', () => {
  assert.equal(isDmMediaRef('https://evil.example/pixel.png', PROJECT), false);
  assert.equal(isDmMediaRef(`https://evil.example/storage/v1/object/public/dm-media/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`https://abcd1234.supabase.co@evil.example/storage/v1/object/public/dm-media/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`https://abcd1234.supabase.co.evil.example/storage/v1/object/public/dm-media/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`http://abcd1234.supabase.co/storage/v1/object/public/dm-media/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`${PROJECT}/storage/v1/object/public/avatars/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`${PROJECT}/storage/v1/object/public/dm-media/other/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef('file:///var/mobile/secret.jpg', PROJECT), false);
  assert.equal(isDmMediaRef('content://media/1', PROJECT), false);
  assert.equal(isDmMediaRef('data:image/png;base64,AAAA', PROJECT), false);
  assert.equal(isDmMediaRef('javascript:alert(1)', PROJECT), false);
});

test('malformed paths are refused', () => {
  assert.equal(isDmMediaRef('', PROJECT), false);
  assert.equal(isDmMediaRef(null, PROJECT), false);
  assert.equal(isDmMediaRef(undefined, PROJECT), false);
  assert.equal(isDmMediaRef(`${CONV}/${ME}/../x.jpg`, PROJECT), false);
  assert.equal(isDmMediaRef(`${CONV}/${ME}/a..b.jpg`, PROJECT), false);
  assert.equal(isDmMediaRef(`${CONV}/${ME}/`, PROJECT), false);
  assert.equal(isDmMediaRef(`${CONV}/${ME}/a/b.jpg`, PROJECT), false);
  assert.equal(isDmMediaRef(`//evil.example/${path}`, PROJECT), false);
  assert.equal(isDmMediaRef(`${PROJECT}/storage/v1/object/public/dm-media/%E0%A4%A`, PROJECT), false);
});

test('wiring: render resolves through the guard, send validates before the insert', () => {
  const dms = read('services/dms.ts');
  assert.match(dms, /isDmMediaRef\(mediaUrl, SUPABASE_URL, scope\)/);
  assert.match(dms, /isDmMediaRef\(input\.mediaUrl, SUPABASE_URL, \{ conversationId: input\.conversationId, senderId: input\.senderId \}\)/);
  assert.doesNotMatch(dms, /\^\(https\?\|file\|content\|data\)/);
  const screen = read('screens/dms/DMChatScreen.tsx');
  assert.match(screen, /resolveDmMediaUrl\(raw, \{ conversationId: message\.conversation_id \}\)/);
  assert.match(screen, /resolveDmMediaUrl\(mediaPath, \{ conversationId \}\)/);
});
