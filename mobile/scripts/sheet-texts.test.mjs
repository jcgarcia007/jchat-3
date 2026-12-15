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
