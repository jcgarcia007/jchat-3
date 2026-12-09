// WEB-INV1: bulk creation of NEW inventory items from a CSV. Run from web/:  node --test scripts/inventory-items-csv.test.mjs
import assert from "node:assert/strict";
import test from "node:test";
import { loadTs } from "./_load-ts.mjs";

const M = await loadTs(new URL("../lib/inventoryItemsCsv.ts", import.meta.url).pathname);
const { buildItemsTemplate, parseItemsCsv, parseMoneyCents, templateHeaders, MAX_ROWS, MAX_FILE_BYTES } = M;

const EMPTY = { itemNames: [], barcodes: [], categoryNames: [], supplierNames: [] };
const H_EN = "Name,Category,Price,Description,Initial stock,Low-stock alert,Par level,Cost,Barcode,Supplier,ID required 21+";
const H_ES = "Nombre,Categoría,Precio,Descripción,Stock inicial,Alerta de bajo stock,Nivel par,Costo,Código de barras,Proveedor,Requiere identificación 21+";
const file = (header, ...lines) => [header, ...lines].join("\r\n");
const one = (line, existing = EMPTY, header = H_EN) => parseItemsCsv(file(header, line), existing);
const errorsOf = (line, existing, header) => { const r = one(line, existing, header); assert.ok(r.ok); return r.rows[0].errors ?? [r.rows[0].status]; };

test("headers in English and Spanish give the same item", () => {
  const en = parseItemsCsv(file(H_EN, "Taco,Food,3.50,,10,2,20,1.2,123,Acme,no"), EMPTY);
  const es = parseItemsCsv(file(H_ES, "Taco,Food,3.50,,10,2,20,1.2,123,Acme,no"), EMPTY);
  assert.ok(en.ok && es.ok);
  assert.deepEqual(en.rows, es.rows);
  const it = en.rows[0].item;
  assert.equal(en.rows[0].status, "create");
  assert.deepEqual(it, { name: "Taco", category: "Food", priceCents: 350, description: null, stock: 10, lowStockThreshold: 2, parLevel: 20, costCents: 120, barcode: "123", supplier: "Acme", idRequired: false });
});

test("headers: any case, accents or not, with BOM, extra columns ignored, other order", () => {
  const r = parseItemsCsv("﻿REQUIERE IDENTIFICACION 21+,PRECIO,categoria,NOMBRE,Notas\r\nsi,\"5,5\",Bebidas,Ron,x", EMPTY);
  assert.ok(r.ok);
  assert.equal(r.rows[0].status, "create");
  assert.equal(r.rows[0].item.priceCents, 550);
  assert.equal(r.rows[0].item.idRequired, true);
});

test("decimal comma and point; plain amounts only", () => {
  assert.equal(parseMoneyCents("12.50"), 1250);
  assert.equal(parseMoneyCents("12,50"), 1250);
  assert.equal(parseMoneyCents("12"), 1200);
  assert.equal(parseMoneyCents("$12.5"), 1250);
  assert.equal(parseMoneyCents("0.05"), 5);
  for (const bad of ["", "abc", "1,234.50", "12.505", "-3", "1e3", "12.", ".5"]) assert.equal(parseMoneyCents(bad), null, bad);
});

test("price: required, > 0, within the maximum", () => {
  assert.deepEqual(errorsOf("A,C,,,,,,,,,no"), ["priceRequired"]);
  assert.deepEqual(errorsOf("A,C,0,,,,,,,,no"), ["priceInvalid"]);
  assert.deepEqual(errorsOf("A,C,abc,,,,,,,,no"), ["priceInvalid"]);
  assert.deepEqual(errorsOf("A,C,10000,,,,,,,,no"), ["priceTooHigh"]);
  assert.equal(one("A,C,9999.99,,,,,,,,no").rows[0].status, "create");
});

test("required columns missing from the header → file error naming them", () => {
  const r = parseItemsCsv("Name,Category\r\nA,B", EMPTY);
  assert.deepEqual(r, { ok: false, error: "headers", missing: ["price", "id21"] });
  assert.deepEqual(parseItemsCsv("nombre,precio\r\nA,1", EMPTY).missing, ["category", "id21"]);
});

test("empty file, header only, blank lines", () => {
  assert.deepEqual(parseItemsCsv("", EMPTY), { ok: false, error: "empty" });
  assert.deepEqual(parseItemsCsv(H_EN, EMPTY), { ok: false, error: "empty" });
  assert.deepEqual(parseItemsCsv(`${H_EN}\r\n\r\n,,,,,,,,,,\r\n`, EMPTY), { ok: false, error: "empty" });
});

test("ID 21+: yes/no variants accepted; empty or anything else is a row error", () => {
  for (const v of ["sí", "si", "SI", "yes", "Yes", "true", "1"]) assert.equal(one(`A,C,1,,,,,,,,${v}`).rows[0].item.idRequired, true, v);
  for (const v of ["no", "NO", "false", "0"]) assert.equal(one(`A,C,1,,,,,,,,${v}`).rows[0].item.idRequired, false, v);
  assert.deepEqual(errorsOf("A,C,1,,,,,,,,"), ["idRequired"]);
  for (const v of ["maybe", "2", "s", "21"]) assert.deepEqual(errorsOf(`A,C,1,,,,,,,,${v}`), ["idInvalid"], v);
});

test("duplicates: against existing items (no case, no extra spaces) and inside the file; errors claim nothing", () => {
  const ex = { ...EMPTY, itemNames: ["Cerveza  Lager"] };
  const r = parseItemsCsv(file(H_EN, "cerveza lager,Drinks,6,,,,,,,,yes", "Taco,Food,3,,,,,,,,no", " TACO ,Food,3,,,,,,,,no", "Pizza,Food,abc,,,,,,,,no", "Pizza,Food,9,,,,,,,,no"), ex);
  assert.ok(r.ok);
  assert.deepEqual(r.rows.map((x) => x.status), ["skip", "create", "skip", "error", "create"]);
  assert.equal(r.rows[0].reason, "exists");
  assert.equal(r.rows[2].reason, "duplicateInFile");
  assert.deepEqual(r.counts, { create: 2, skip: 2, error: 1 });
});

test("a duplicate of an existing item is skipped even when the rest of its row has errors", () => {
  const r = one("Taco,,,,,,,,,,", { ...EMPTY, itemNames: ["taco"] });
  assert.equal(r.rows[0].status, "skip");
});

test("stock: empty = null (no stock control), 0 = real zero with a warning, invalid values are errors", () => {
  assert.equal(one("A,C,1,,,,,,,,no").rows[0].item.stock, null);
  const zero = one("A,C,1,,0,,,,,,no").rows[0];
  assert.equal(zero.item.stock, 0);
  assert.deepEqual(zero.warnings, ["stockZero"]);
  assert.deepEqual(one("A,C,1,,5,,,,,,no").rows[0].warnings, []);
  for (const v of ["-1", "2.5", "x", "1e3", "1000001"]) assert.deepEqual(errorsOf(`A,C,1,,${v},,,,,,no`), ["stockInvalid"], v);
});

test("threshold, par and cost: optional; invalid values are errors; defaults stay null", () => {
  const it = one("A,C,1,,,,,,,,no").rows[0].item;
  assert.equal(it.lowStockThreshold, null);
  assert.equal(it.parLevel, null);
  assert.equal(it.costCents, null);
  assert.deepEqual(errorsOf("A,C,1,,,-2,,,,,no"), ["thresholdInvalid"]);
  assert.deepEqual(errorsOf("A,C,1,,,,1.5,,,,no"), ["parInvalid"]);
  assert.deepEqual(errorsOf("A,C,1,,,,,abc,,,no"), ["costInvalid"]);
  assert.deepEqual(errorsOf("A,C,1,,,,,10000,,,no"), ["costTooHigh"]);
  assert.equal(one("A,C,1,,,0,0,0,,,no").rows[0].item.costCents, 0);
});

test("formula protection: the exporter's apostrophe is removed; text is kept as text", () => {
  const r = one("'=cmd|' /C calc'!A0,'@Cat,1,'+note,,,,,,'-Sup,no");
  assert.ok(r.ok);
  const it = r.rows[0].item;
  assert.equal(it.name, "=cmd|' /C calc'!A0");
  assert.equal(it.category, "@Cat");
  assert.equal(it.description, "+note");
  assert.equal(it.supplier, "-Sup");
  // A raw formula without the apostrophe is not executed or altered by the reader: it stays a plain string.
  assert.equal(one("=SUM(1),C,1,,,,,,,,no").rows[0].item.name, "=SUM(1)");
});

test("lengths: name 1–120, category, supplier, description, barcode", () => {
  assert.deepEqual(errorsOf(`${"x".repeat(121)},C,1,,,,,,,,no`), ["nameTooLong"]);
  assert.equal(one(`${"x".repeat(120)},C,1,,,,,,,,no`).rows[0].status, "create");
  assert.deepEqual(errorsOf(`A,${"c".repeat(121)},1,,,,,,,,no`), ["categoryTooLong"]);
  assert.deepEqual(errorsOf(`A,C,1,${"d".repeat(501)},,,,,,,no`), ["descriptionTooLong"]);
  assert.deepEqual(errorsOf(`A,C,1,,,,,,${"9".repeat(65)},,no`), ["barcodeTooLong"]);
  assert.deepEqual(errorsOf(`A,C,1,,,,,,,${"s".repeat(121)},no`), ["supplierTooLong"]);
  assert.deepEqual(errorsOf(",C,1,,,,,,,,no"), ["nameRequired"]);
});

test("barcode: unique per business — against existing ones and inside the file", () => {
  const ex = { ...EMPTY, barcodes: ["777"] };
  assert.deepEqual(errorsOf("A,C,1,,,,,,777,,no", ex), ["barcodeExists"]);
  const r = parseItemsCsv(file(H_EN, "A,C,1,,,,,,555,,no", "B,C,1,,,,,,555,,no"), EMPTY);
  assert.deepEqual(r.rows.map((x) => x.status), ["create", "error"]);
  assert.deepEqual(r.rows[1].errors, ["barcodeExists"]);
});

test("new categories and suppliers: only from rows that will be created, matched without case, first spelling kept", () => {
  const ex = { ...EMPTY, categoryNames: ["Bebidas", "Drinks"], supplierNames: ["Acme"] };
  const r = parseItemsCsv(file(H_EN,
    "A,bebidas,1,,,,,,,acme,no",
    "B,Postres,1,,,,,,,Nuevo Prov,no",
    "C,POSTRES,1,,,,,,,nuevo  prov,no",
    "D,Solo Error,abc,,,,,,,Otro,no"), ex);
  assert.ok(r.ok);
  assert.deepEqual(r.newCategories, ["Postres"]);
  assert.deepEqual(r.newSuppliers, ["Nuevo Prov"]);
});

test("limits: more than 500 data rows and files over 1 MB are refused whole", () => {
  const many = file(H_EN, ...Array.from({ length: MAX_ROWS + 1 }, (_, i) => `Item ${i},C,1,,,,,,,,no`));
  assert.deepEqual(parseItemsCsv(many, EMPTY), { ok: false, error: "tooManyRows" });
  const exactly = file(H_EN, ...Array.from({ length: MAX_ROWS }, (_, i) => `Item ${i},C,1,,,,,,,,no`));
  assert.equal(parseItemsCsv(exactly, EMPTY).counts.create, MAX_ROWS);
  assert.deepEqual(parseItemsCsv(exactly, EMPTY, MAX_FILE_BYTES + 1), { ok: false, error: "tooLarge" });
});

test("quoted cells with commas, quotes and line breaks", () => {
  const r = parseItemsCsv(`${H_EN}\r\n"Taco, ""grande""","Food ""x""",3,"line1\nline2",,,,,,,no`, EMPTY);
  assert.ok(r.ok);
  assert.equal(r.rows[0].item.name, 'Taco, "grande"');
  assert.equal(r.rows[0].item.description, "line1 line2");
});

test("round trip: the generated template, as downloaded, reads without errors and gives 2 'create' rows (es and en)", () => {
  for (const locale of ["es", "en"]) {
    const csv = buildItemsTemplate(locale);
    assert.ok(csv.startsWith("﻿"), "BOM");
    assert.ok(csv.includes("\r\n"), "CRLF");
    assert.equal(csv.replace(/^\uFEFF/, "").split("\r\n")[0], templateHeaders(locale).map((h) => `"${h}"`).join(","));
    const r = parseItemsCsv(csv, EMPTY);
    assert.ok(r.ok, locale);
    assert.deepEqual(r.rows.map((x) => x.status), ["create", "create"]);
    assert.deepEqual(r.rows.map((x) => x.item.idRequired), [false, true], "one food, one 21+ drink");
    assert.ok(r.rows[1].item.barcode, "the drink has a barcode");
    assert.deepEqual(r.counts, { create: 2, skip: 0, error: 0 });
  }
});

test("the template protects formulas like every other export (no cell starts with = + - @)", () => {
  for (const locale of ["es", "en"]) {
    for (const cell of buildItemsTemplate(locale).replace(/^﻿/, "").split(/\r\n|,/)) assert.ok(!/^"?[=+\-@]/.test(cell), cell);
  }
});

// ── WEB-INV1b: pairing of RETURNING rows with sent rows ─────────────────────
test("matchInsertedIds: response in a different order → every id goes to its own item (so cost and stock movement do too)", () => {
  const sent = [{ name: "Lager Beer", cost: 210, stock: 120 }, { name: "Veggie Wrap", cost: 300, stock: 0 }, { name: "Whisky  Shot", cost: 900, stock: 10 }];
  const returned = [{ id: "id-whisky", name: "Whisky Shot" }, { id: "id-lager", name: "Lager Beer" }, { id: "id-wrap", name: "veggie wrap" }];
  const ids = M.matchInsertedIds(sent.map((s) => s.name), returned);
  assert.deepEqual(ids, ["id-lager", "id-wrap", "id-whisky"]);
  const costs = Object.fromEntries(sent.map((s, k) => [ids[k], s.cost]));
  assert.deepEqual(costs, { "id-lager": 210, "id-wrap": 300, "id-whisky": 900 });
});

test("matchInsertedIds: missing, extra, duplicated or unexpected rows are paired with nothing (never with a neighbour)", () => {
  assert.deepEqual(M.matchInsertedIds(["A", "B"], [{ id: "1", name: "B" }]), [null, "1"]);
  assert.deepEqual(M.matchInsertedIds(["A", "B"], [{ id: "1", name: "A" }, { id: "2", name: "Z" }]), ["1", null]);
  assert.deepEqual(M.matchInsertedIds(["A", "B"], [{ id: "1", name: "A" }, { id: "2", name: "A" }, { id: "3", name: "B" }]), [null, "3"]);
  assert.deepEqual(M.matchInsertedIds(["A", "A"], [{ id: "1", name: "A" }, { id: "2", name: "A" }]), [null, null]);
  assert.deepEqual(M.matchInsertedIds(["A"], []), [null]);
  assert.deepEqual(M.matchInsertedIds([], []), []);
});
