// APP-R2: the venue chat's KeyboardAvoidingView must not use behavior 'height' on Android. Run from mobile/:  node scripts/chat-keyboard-avoiding.test.mjs
//
// Why: 'height' computes bottom = state.bottom + frame.y + frame.height - keyboardTop, i.e. it feeds its own previous result back into
// the next one, and the chat hides the avatar strip while the keyboard is open (ChatTopBar, useKeyboardOpen), which changes the frame.
// When the IME reports a keyboard of height <= 0 (Gboard floating / handwriting toolbar, hardware keyboard, Android 15 emulator
// images: keyboardDidShow y=890 h=-24 or h=0) the two feed each other: onLayout fires ~50 times a second between two heights and the
// input cannot be typed in. 'padding' is a pure function of the keyboard top and settles. Reproduced on Pixel_8 (API 35) in the real chat.
// LIMITS: reads the source; the behaviour itself was checked on emulators (see docs/handoff/INFORME.md, APP-R2).

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const SRC = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'screens', 'chat', 'ChatRoomScreen.tsx'), 'utf8');
const KAV = SRC.slice(SRC.indexOf('<KeyboardAvoidingView'), SRC.indexOf('<FlatList', SRC.indexOf('<KeyboardAvoidingView')));

test('chat room KeyboardAvoidingView is found', () => {
  assert.ok(KAV.length > 0 && KAV.includes('keyboardVerticalOffset'), 'could not locate the chat KeyboardAvoidingView');
});

test("chat room KeyboardAvoidingView never uses behavior 'height'", () => {
  assert.ok(!/behavior=\{[^}]*'height'/.test(KAV) && !/behavior="height"/.test(KAV), "behavior 'height' loops with an IME of height <= 0");
});

test("chat room KeyboardAvoidingView uses behavior 'padding'", () => {
  assert.match(KAV, /behavior="padding"/);
});
