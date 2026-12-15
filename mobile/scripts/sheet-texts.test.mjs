// E6 — text size changed with a sheet open (H2), the language of the clash sheet (H7) and the TOD buttons (H3).
// Run from mobile/:  node --test scripts/sheet-texts.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const src = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const chat = src('screens/chat/ChatRoomScreen.tsx');

test('H2: the entry sheet and the name sheet are laid out again when the text size changes', () => {
  assert.match(chat, /key=\{`entry-sheet-\$\{fontScale\}`\}/);
  assert.match(src('components/chat/VenueNameSheet.tsx'), /key=\{`venue-name-\$\{fontScale\}`\}/);
});

test('H7: the sheet opened by a nickname clash keeps the language of the entry sheet; from the menu, the app language', () => {
  assert.match(chat, /setClashSheetLang\(sheetLangRef\.current\); setNameSheetOpen\(true\)/);
  assert.match(chat, /language=\{clashSheetLang \?\? matchLanguage\}/);
  assert.match(chat, /setNameSheetOpen\(false\); setClashSheetLang\(null\)/);
});

test('H3: the Truth / Dare / Random buttons wrap instead of cutting their word', () => {
  const card = src('components/games/TodRoundCard.tsx');
  assert.match(card, /choices: \{ flexDirection: 'row', flexWrap: 'wrap'/);
  assert.doesNotMatch(card.slice(card.indexOf('CHOICES.map'), card.indexOf('CHOICES.map') + 900), /numberOfLines/);
});

// E6b — the two fixed lines of the entry sheet are the short, approved texts. The location gate keeps the long one.
const locale = (lang) => JSON.parse(src(`i18n/locales/${lang}/chat.json`)).chatRoom;

test('E6b: the entry sheet uses the short location and 24 h lines, word for word', () => {
  assert.equal(locale('es').geoWhyShort, 'Usamos tu ubicación solo para confirmar que estás en {{business}}. No guardamos tu ubicación exacta.');
  assert.equal(locale('en').geoWhyShort, "We use your location only to confirm you're at {{business}}. We don't store your exact location.");
  assert.equal(locale('es').retention24h, 'Los mensajes se borran a las 24 horas (salvo fijados o reportados).');
  assert.equal(locale('en').retention24h, 'Messages are deleted after 24 hours (except pinned or reported ones).');
  const block = chat.slice(chat.indexOf('const finePrint ='), chat.indexOf('const finePrint =') + 1200);
  assert.match(block, /testID="chat-geo-why"[\s\S]{0,200}gt\('chatRoom\.geoWhyShort'/);
  assert.match(block, /testID="chat-retention-24h"[\s\S]{0,200}gt\('chatRoom\.retention24h'\)/);
});

test('E6b: the screen that asks for the location permission keeps the full explanation', () => {
  for (const lang of ['es', 'en']) assert.ok(locale(lang).geoWhy.length > 150, lang);
  assert.match(chat, /'permission_denied'\s*\?\s*gt\('chatRoom\.geoWhy'/);
  assert.match(src('utils/locationGate.ts'), /'chatRoom\.geoWhy'/);
});
