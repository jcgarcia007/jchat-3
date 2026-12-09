// WEB-INV1: static checks of the inventory page/import component and the messages. Run from web/:  node --test scripts/inventory-items-ui.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), "utf8");
const en = JSON.parse(read("messages/en.json"));
const es = JSON.parse(read("messages/es.json"));
const comp = read("app/dashboard/inventory/ItemsCsvImport.tsx");
const page = read("app/dashboard/inventory/page.tsx");
const lib = read("lib/inventoryItemsCsv.ts");

const leaves = (o, prefix = "") => Object.entries(o).flatMap(([k, v]) => (v && typeof v === "object" ? leaves(v, `${prefix}${k}.`) : [`${prefix}${k}`]));

test("inventoryBulk: same keys in English and Spanish, no empty text", () => {
  assert.deepEqual(leaves(en.inventoryBulk).sort(), leaves(es.inventoryBulk).sort());
  for (const m of [en.inventoryBulk, es.inventoryBulk]) for (const k of leaves(m)) assert.ok(k.split(".").reduce((a, p) => a[p], m).trim() !== "", k);
});

test("every message key the component uses exists (static keys, error codes and file errors)", () => {
  const keys = new Set([...comp.matchAll(/\bt\("([A-Za-z0-9_.]+)"/g)].map((m) => m[1]));
  for (const code of [...lib.matchAll(/errors\.push\("([A-Za-z]+)"\)/g)].map((m) => m[1])) keys.add(`errors.${code}`);
  for (const k of ["fileError.empty", "fileError.headers", "fileError.tooManyRows", "fileError.tooLarge"]) keys.add(k);
  assert.ok(keys.size > 30);
  for (const m of [en.inventoryBulk, es.inventoryBulk]) {
    for (const k of keys) assert.ok(k.split(".").reduce((a, p) => a?.[p], m) !== undefined, `missing ${k}`);
  }
});

test("new items are created HIDDEN and available, with no service key and no update of existing items", () => {
  assert.match(comp, /is_published:\s*false/);
  assert.match(comp, /is_available:\s*true/);
  assert.ok(!/service_role|SERVICE_ROLE|supabaseAdmin/.test(comp));
  assert.ok(!/\.update\(/.test(comp) && !/\.delete\(/.test(comp), "ADD ONLY");
  assert.ok(!/dangerouslySetInnerHTML|innerHTML/.test(comp), "CSV text is only shown as text");
  assert.match(comp, /menu_categories[\s\S]{0,200}is_published:\s*false/, "new categories are created unpublished");
});

test("nothing is written before the confirm button: the file handler only reads", () => {
  const onFile = /async function onFile[\s\S]*?\n  }\n\n  function reasonOf/.exec(comp)?.[0] ?? "";
  assert.ok(onFile.length > 200);
  assert.ok(!/\.insert\(|\.upsert\(|\.update\(|\.delete\(/.test(onFile));
});

test("point 4: 'Add a product' creates the item unpublished (demo path too) and the success text says to publish it from Menu", () => {
  assert.equal((page.match(/is_published:\s{2,}false/g) ?? []).length, 2);
  assert.ok(!/is_published:\s+true,\s*\n\s*supplier_id/.test(page));
  assert.match(en.dashboardCommon.inventoryAddedSuccess, /publish/i);
  assert.match(es.dashboardCommon.inventoryAddedSuccess, /publícalo/i);
});

test("point 4: stock_count null = 'no stock control' — not hidden, not out of stock, not counted, own text es/en", () => {
  assert.match(page, /stock_count: number \| null/);
  assert.match(page, /function isOutOfStock[\s\S]*?item\.stock_count !== null && item\.stock_count <= 0/);
  assert.match(page, /function isLowStock[\s\S]*?item\.stock_count !== null/);
  assert.match(page, /if \(item\.stock_count === null\) return "untracked"/);
  assert.match(page, /if \(sk === "untracked"\) return t\("inventoryNoStockControl"\)/, "export status column");
  assert.equal(en.dashboardCommon.inventoryNoStockControl, "No stock control");
  assert.equal(es.dashboardCommon.inventoryNoStockControl, "Sin control de stock");
  // the "Hidden" badge is only drawn for the 'out' state, which excludes null
  assert.match(page, /sk === "out"\) return \(\s*<span[\s\S]{0,400}hiddenBadge/);
});

test("WEB-INV1b: ids come from RETURNING name pairing; a successful insert is never retried", () => {
  assert.match(comp, /\.select\("id, name"\)/);
  assert.ok(!/ids\[k\]\.id/.test(comp), "no pairing by position");
  const ok = /if \(!err\) \{[\s\S]*?\} else \{/.exec(comp)?.[0] ?? "";
  assert.ok(ok.includes("matchInsertedIds") && !/\.insert\(/.test(ok), "the success branch pairs by name and does not insert again");
  assert.match(comp, /\} else \{\s*\/\/ One request is atomic[\s\S]*?insert\(c\.payload\)/, "per-row retry only after an error");
  assert.ok(en.inventoryBulk.writeError.unlinked && es.inventoryBulk.writeError.unlinked);
});
