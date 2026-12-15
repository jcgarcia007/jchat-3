// E6c: in Spanish the game is called «Verdad o Reto» everywhere a person reads it (app and web); in English it stays "Truth or Dare".
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const strings = (value, trail = '') => (typeof value === 'string' ? [[trail, value]] : value && typeof value === 'object' ? Object.entries(value).flatMap(([k, v]) => strings(v, trail ? `${trail}.${k}` : k)) : []);
const readJson = (file) => JSON.parse(readFileSync(file, 'utf8'));

test('no Spanish text of the app calls the game "Truth or Dare"', () => {
  const dir = path.join(root, 'i18n/locales/es');
  const bad = readdirSync(dir).filter((f) => f.endsWith('.json')).flatMap((f) => strings(readJson(path.join(dir, f))).filter(([, v]) => /truth or dare/i.test(v)).map(([k]) => `${f}:${k}`));
  assert.deepEqual(bad, []);
});

test('no Spanish text of the web dashboard calls the game "Truth or Dare"', () => {
  const bad = strings(readJson(path.join(root, '..', 'web/messages/es.json'))).filter(([, v]) => /truth or dare/i.test(v)).map(([k]) => k);
  assert.deepEqual(bad, []);
});

const find = (file, key) => strings(readJson(path.join(root, file))).find(([k]) => k.endsWith(key))?.[1];

test('the Spanish entry sheet and settings say «Verdad o Reto»; English keeps "Truth or Dare"', () => {
  assert.equal(find('i18n/locales/es/match.json', 'gamesGlobalHint'), 'Match y Verdad o Reto en este local. Cámbialo cuando quieras en Ajustes.');
  assert.equal(find('i18n/locales/es/settings.json', 'gamesSub'), 'Match y Verdad o Reto en todos los locales.');
  assert.equal(find('i18n/locales/en/match.json', 'gamesGlobalHint'), 'Match and Truth or Dare at this venue. Change it anytime in Settings.');
  assert.equal(readJson(path.join(root, 'i18n/locales/en/tod.json')).title, 'Truth or Dare');
});
