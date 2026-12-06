// Tests for lib/inventoryCsv.ts: the inventory importer reads what the inventory exports (and the plain template). Run from web/:
//   node --test scripts/inventory-csv.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';
import ts from 'typescript';

const dir = mkdtempSync(join(tmpdir(), 'invcsv-'));
async function load(name) {
  const file = join(dir, `${name}.mjs`);
  writeFileSync(file, ts.transpileModule(readFileSync(new URL(`../lib/${name}.ts`, import.meta.url), 'utf8'), { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText);
  return import(pathToFileURL(file).href);
}
const { csvDocument, csvNumber } = await load('csv');
const { parseInventoryCsv, readCsvRecords, unprotectCsvText } = await load('inventoryCsv');
const messages = (l) => JSON.parse(readFileSync(new URL(`../messages/${l}.json`, import.meta.url), 'utf8')).dashboardCommon;

/** What the inventory page writes: the same columns, the same labels, the same cells (handleExport / buildExportCsv). */
function exportFor(l, items) {
  const m = messages(l);
  const head = [m.analyticsProductColumnLabel, m.inventoryCategoryLabel, m.inventorySupplierColumnLabel, m.inventoryStockColumnLabel,
    m.inventoryAlertAtColumnLabel, m.inventoryParColumnLabel, m.inventoryCostColumnLabel, m.inventoryValueColumnLabel, m.inventoryStatusColumnLabel];
  return csvDocument([head, ...items.map((i) => [i.name, 'Drinks', 'ACME, Inc.', i.stock, 5, null, csvNumber(1.5), csvNumber(i.stock * 1.5), 'OK'])]);
}
const ITEMS = [
  { name: 'Hamburger', stock: 50 },
  { name: 'Coca-Cola, 33 cl', stock: 100 },
  { name: 'Pizza "Margherita"', stock: 7 },
  { name: '=Mystery box', stock: 3 },
  { name: '-Minus', stock: 4 },
  { name: '@home', stock: 5 },
  { name: '+Plus', stock: 6 },
  { name: 'Café ñandú', stock: 0 },
];

for (const l of ['es', 'en']) {
  test(`export → import gives the same rows (${l})`, () => {
    assert.deepEqual(parseInventoryCsv(exportFor(l, ITEMS)), ITEMS);
  });
}

test('the export labels are recognised in both languages (guards drift of the messages)', () => {
  for (const l of ['es', 'en']) {
    const m = messages(l);
    const text = `"${m.analyticsProductColumnLabel}","${m.inventoryStockColumnLabel}"\r\n"X",1`;
    assert.deepEqual(parseInventoryCsv(text), [{ name: 'X', stock: 1 }], l);
  }
});

test('the plain template still works', () => {
  assert.deepEqual(parseInventoryCsv('name,stock\nHamburger,50\nFrench Fries,30\nCoca Cola,100\n'), [
    { name: 'Hamburger', stock: 50 }, { name: 'French Fries', stock: 30 }, { name: 'Coca Cola', stock: 100 },
  ]);
});

test('stock_count header, uppercase and spaces around headers', () => {
  assert.deepEqual(parseInventoryCsv(' Name , STOCK_COUNT \nA,1'), [{ name: 'A', stock: 1 }]);
});

test('BOM with and without quoted headers; CRLF, LF and CR line ends', () => {
  const rows = [{ name: 'A', stock: 1 }, { name: 'B', stock: 2 }];
  assert.deepEqual(parseInventoryCsv('﻿name,stock\nA,1\nB,2'), rows);
  assert.deepEqual(parseInventoryCsv('﻿"name","stock"\r\n"A",1\r\n"B",2'), rows);
  assert.deepEqual(parseInventoryCsv('"name","stock"\r"A",1\r"B",2\r'), rows);
});

test('quoted cells with commas, doubled quotes and line breaks', () => {
  const text = 'name,stock\n"a, b",1\n"say ""hi""",2\n"two\nlines",3\n';
  assert.deepEqual(parseInventoryCsv(text), [{ name: 'a, b', stock: 1 }, { name: 'say "hi"', stock: 2 }, { name: 'two\nlines', stock: 3 }]);
});

test('a quoted number and extra columns in any order', () => {
  assert.deepEqual(parseInventoryCsv('category,stock,name\n"Drinks","12","Beer"'), [{ name: 'Beer', stock: 12 }]);
});

test('the protective apostrophe is removed only before = + - @', () => {
  assert.equal(unprotectCsvText("'=x"), '=x');
  assert.equal(unprotectCsvText("'+x"), '+x');
  assert.equal(unprotectCsvText("'-x"), '-x');
  assert.equal(unprotectCsvText("'@x"), '@x');
  assert.equal(unprotectCsvText("'plain"), "'plain");
  assert.equal(unprotectCsvText("O'Brien"), "O'Brien");
  assert.equal(unprotectCsvText("'"), "'");
  assert.equal(unprotectCsvText('=x'), '=x');
  assert.deepEqual(parseInventoryCsv('name,stock\n"\'=Mystery",3\n"\'Quoted name",4'), [{ name: '=Mystery', stock: 3 }, { name: "'Quoted name", stock: 4 }]);
});

test('empty file, header only, whitespace only', () => {
  assert.deepEqual(parseInventoryCsv(''), []);
  assert.deepEqual(parseInventoryCsv('﻿'), []);
  assert.deepEqual(parseInventoryCsv('name,stock'), []);
  assert.deepEqual(parseInventoryCsv('\n\n  \n'), []);
});

test('unknown headers give nothing', () => {
  assert.deepEqual(parseInventoryCsv('item,qty\nA,1'), []);
  assert.deepEqual(parseInventoryCsv('name,qty\nA,1'), []);
  assert.deepEqual(parseInventoryCsv('stock\n1'), []);
});

test('bad rows are skipped: empty name, non-numeric stock; blank lines ignored; a row with no stock cell reads 0 (as before)', () => {
  assert.deepEqual(parseInventoryCsv('name,stock\n,5\nA,abc\n\nB\nC,7\n'), [{ name: 'B', stock: 0 }, { name: 'C', stock: 7 }]);
});

test('an unclosed quote does not hang or throw', () => {
  assert.deepEqual(parseInventoryCsv('name,stock\n"A,1'), [{ name: 'A,1', stock: 0 }]);
  assert.ok(Array.isArray(readCsvRecords('"a')));
});
