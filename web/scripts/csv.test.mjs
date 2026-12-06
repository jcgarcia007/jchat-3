// Unit tests for lib/csv.ts (CSV cells without spreadsheet formulas). Run from web/:
//   node --test scripts/csv.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'csv-'));
const file = join(dir, 'csv.mjs');
writeFileSync(file, ts.transpileModule(readFileSync(new URL('../lib/csv.ts', import.meta.url), 'utf8'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
const { csvCell, csvDocument, csvNumber, csvRow } = await import(pathToFileURL(file).href);

test('plain text is always quoted', () => {
  assert.equal(csvCell('Burger'), '"Burger"');
});

test('commas and line breaks stay inside the quotes', () => {
  assert.equal(csvCell('a,b'), '"a,b"');
  assert.equal(csvCell('line1\nline2'), '"line1\nline2"');
  assert.equal(csvCell('line1\r\nline2'), '"line1\r\nline2"');
});

test('inner quotes are doubled', () => {
  assert.equal(csvCell('say "hi"'), '"say ""hi"""');
});

test('text that starts with a formula character gets a leading apostrophe', () => {
  for (const c of ['=', '+', '-', '@', '\t', '\r']) {
    assert.equal(csvCell(`${c}SUM(A1)`), `"'${c}SUM(A1)"`, JSON.stringify(c));
  }
  assert.equal(csvCell('=HYPERLINK("http://x","y")'), '"\'=HYPERLINK(""http://x"",""y"")"');
});

test('a dangerous character in the middle is left alone', () => {
  assert.equal(csvCell('a=b'), '"a=b"');
  assert.equal(csvCell('x-y'), '"x-y"');
  assert.equal(csvCell(' =x'), '" =x"');
});

test('numbers are written as numbers: unquoted, no apostrophe, negatives too', () => {
  assert.equal(csvCell(12), '12');
  assert.equal(csvCell(-12), '-12');
  assert.equal(csvCell(0), '0');
  assert.equal(csvCell(-3.5), '-3.5');
  assert.equal(csvCell(csvNumber(12.5)), '12.50');
  assert.equal(csvCell(csvNumber(-12.5)), '-12.50');
  assert.equal(csvCell(csvNumber(3, 0)), '3');
});

test('non-finite numbers become an empty cell, not NaN', () => {
  assert.equal(csvCell(Number.NaN), '');
  assert.equal(csvCell(csvNumber(Number.POSITIVE_INFINITY)), '');
  assert.equal(csvCell(csvNumber(null)), '');
});

test('empty string, null and undefined are empty quoted cells', () => {
  assert.equal(csvCell(''), '""');
  assert.equal(csvCell(null), '""');
  assert.equal(csvCell(undefined), '""');
});

test('a numeric-looking STRING is text: a negative one is defused', () => {
  assert.equal(csvCell('-5'), '"\'-5"');
  assert.equal(csvCell('5'), '"5"');
});

test('rows and documents', () => {
  assert.equal(csvRow(['a', 1, csvNumber(2), null]), '"a",1,2.00,""');
  assert.equal(csvDocument([['h'], ['=x', -1]]), '﻿"h"\r\n"\'=x",-1');
  assert.equal(csvDocument([]), '﻿');
  assert.equal(csvRow([]), '');
});
