/**
 * Bulk creation of NEW inventory items from a CSV (WEB-INV1) — pure module, no I/O, testable with node:test.
 *
 * Builds the full template (lib/csv.ts format: BOM, quoted cells, CRLF, formula protection) and reads it back, classifying every row WITHOUT
 * touching the database: `create` (will be created), `skip` (already exists / repeated in the file) or `error` (a reason the owner can fix).
 * The page shows that preview and only writes after the owner confirms. ADD ONLY: an existing item is never modified.
 *
 * Headers are accepted in Spanish and English (any case, with or without accents); unknown columns are ignored. The text of a cell is
 * untrusted: it is only ever shown as text, and the exporter's protective apostrophe (`'=x`) is removed like in lib/inventoryCsv.ts.
 *
 * Limits (proposals, see the report): file ≤ 1 MB, ≤ 500 rows, name 1–120, category/supplier ≤ 120, description ≤ 500, barcode ≤ 64,
 * price 0.01–9,999.99, cost 0–9,999.99, whole numbers ≤ 1,000,000. The database has no limit of its own on any of them (only par_level ≥ 0
 * and a unique barcode per business), and the Menu form has none either.
 */
import { csvDocument, type CsvCell } from "./csv";
import { readCsvRecords, unprotectCsvText } from "./inventoryCsv";

export const MAX_ROWS = 500;
export const MAX_FILE_BYTES = 1024 * 1024;
export const NAME_MAX = 120;
export const CATEGORY_MAX = 120;
export const SUPPLIER_MAX = 120;
export const DESCRIPTION_MAX = 500;
export const BARCODE_MAX = 64;
export const PRICE_MAX_CENTS = 999_999;
export const COST_MAX_CENTS = 999_999;
export const INT_MAX = 1_000_000;

export type ItemColumn =
  | "name" | "category" | "price" | "description" | "stock" | "threshold" | "par" | "cost" | "barcode" | "supplier" | "id21";

/** Column order of the template; `required` columns must be present in the header row (and filled in, per row). */
export const ITEM_COLUMNS: readonly { key: ItemColumn; required: boolean; es: string; en: string; extra: readonly string[] }[] = [
  { key: "name",        required: true,  es: "Nombre",                         en: "Name",                extra: ["producto", "product"] },
  { key: "category",    required: true,  es: "Categoría",                      en: "Category",            extra: [] },
  { key: "price",       required: true,  es: "Precio",                         en: "Price",               extra: [] },
  { key: "description", required: false, es: "Descripción",                    en: "Description",         extra: [] },
  { key: "stock",       required: false, es: "Stock inicial",                  en: "Initial stock",       extra: ["stock", "stock_count"] },
  { key: "threshold",   required: false, es: "Alerta de bajo stock",           en: "Low-stock alert",     extra: ["low_stock_threshold"] },
  { key: "par",         required: false, es: "Nivel par",                      en: "Par level",           extra: ["par_level"] },
  { key: "cost",        required: false, es: "Costo",                          en: "Cost",                extra: ["coste"] },
  { key: "barcode",     required: false, es: "Código de barras",               en: "Barcode",             extra: [] },
  { key: "supplier",    required: false, es: "Proveedor",                      en: "Supplier",            extra: [] },
  { key: "id21",        required: true,  es: "Requiere identificación 21+",    en: "ID required 21+",     extra: ["id_required"] },
];

/** Header text → column key (lower case, no accents, single spaces). */
export function normalizeHeader(h: string): string {
  return h.normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/^\ufeff/, "").replace(/\s+/g, " ").trim().toLowerCase();
}

const HEADER_TO_KEY: ReadonlyMap<string, ItemColumn> = new Map(
  ITEM_COLUMNS.flatMap((c) => [c.es, c.en, ...c.extra].map((label) => [normalizeHeader(label), c.key] as const)),
);

/** Names compared without case, accents' case aside, and ignoring extra spaces. */
export function normalizeName(s: string): string {
  return s.replace(/\s+/g, " ").trim().toLowerCase();
}

/**
 * Pairs the rows a bulk INSERT ... RETURNING gave back with the rows that were sent, by normalized NAME (the order of RETURNING rows is not
 * guaranteed). Names are unique inside one import (repeats are skipped), so a name identifies one sent row. Returns, per sent row, the id
 * or null when it cannot be paired (no returned row, or an ambiguous / unexpected one). Each returned row is used at most once.
 */
export function matchInsertedIds(sentNames: string[], returned: { id: string; name: string }[]): (string | null)[] {
  const sentCount = new Map<string, number>();
  for (const n of sentNames) sentCount.set(normalizeName(n), (sentCount.get(normalizeName(n)) ?? 0) + 1);
  const byName = new Map<string, string | null>();
  for (const r of returned) {
    const k = normalizeName(r.name);
    byName.set(k, byName.has(k) ? null : r.id); // the same name returned twice: ambiguous, pair none
  }
  return sentNames.map((n) => {
    const k = normalizeName(n);
    return sentCount.get(k) === 1 ? byName.get(k) ?? null : null;
  });
}

// ── Template ─────────────────────────────────────────────────────────────────

export function templateHeaders(locale: string): string[] {
  return ITEM_COLUMNS.map((c) => (locale === "es" ? c.es : c.en));
}

/** The full template as the file to download: headers in the UI language and two example rows (a food, and a 21+ drink). */
export function buildItemsTemplate(locale: string): string {
  const es = locale === "es";
  const rows: CsvCell[][] = es
    ? [
        ["Hamburguesa clásica", "Comidas", "12.50", "Carne de res, queso y lechuga", 40, 5, 60, "3.20", "", "Proveedor Ejemplo", "no"],
        ["Cerveza lager 355 ml", "Bebidas", "6.00", "", 120, 24, 200, "2.10", "7501234567890", "Distribuidora Ejemplo", "sí"],
      ]
    : [
        ["Classic burger", "Food", "12.50", "Beef patty, cheese and lettuce", 40, 5, 60, "3.20", "", "Example Supplier", "no"],
        ["Lager beer 12 oz", "Drinks", "6.00", "", 120, 24, 200, "2.10", "7501234567890", "Example Distributor", "yes"],
      ];
  return csvDocument([templateHeaders(locale), ...rows]);
}

// ── Parsing ──────────────────────────────────────────────────────────────────

export type RowErrorCode =
  | "nameRequired" | "nameTooLong" | "categoryRequired" | "categoryTooLong" | "priceRequired" | "priceInvalid" | "priceTooHigh"
  | "descriptionTooLong" | "stockInvalid" | "thresholdInvalid" | "parInvalid" | "costInvalid" | "costTooHigh"
  | "barcodeTooLong" | "barcodeInFile" | "barcodeExists" | "supplierTooLong" | "idRequired" | "idInvalid";

export type SkipReason = "exists" | "duplicateInFile";

export interface NewItem {
  name: string;
  category: string;
  priceCents: number;
  description: string | null;
  /** null = no stock control (empty cell). 0 is a real zero: the app hides the item until there is stock. */
  stock: number | null;
  /** null = the table's default. */
  lowStockThreshold: number | null;
  parLevel: number | null;
  costCents: number | null;
  barcode: string | null;
  supplier: string | null;
  idRequired: boolean;
}

export type PreviewRow =
  | { status: "create"; row: number; item: NewItem; warnings: ("stockZero")[] }
  | { status: "skip"; row: number; name: string; reason: SkipReason }
  | { status: "error"; row: number; name: string; errors: RowErrorCode[] };

export type FileError = "empty" | "headers" | "tooManyRows" | "tooLarge";

export interface ItemsPreview {
  ok: true;
  rows: PreviewRow[];
  /** Categories / suppliers that would be created, in first-appearance order, spelled as in the first row that uses them. */
  newCategories: string[];
  newSuppliers: string[];
  counts: { create: number; skip: number; error: number };
}

export type ItemsParseResult = ItemsPreview | { ok: false; error: FileError; missing?: ItemColumn[] };

export interface ExistingCatalog {
  /** Names of the items already in this business (any case/spacing). */
  itemNames: readonly string[];
  /** Barcodes already used in this business (unique per business in the database). */
  barcodes: readonly string[];
  /** Category names (name and, when there is one, name_alt) that already exist. */
  categoryNames: readonly string[];
  supplierNames: readonly string[];
}

/** Dollars (`12.50`, `12,50`, `$12.5`, `12`) → cents, or null when the text is not a plain amount. No thousands separators. */
export function parseMoneyCents(raw: string): number | null {
  const s = raw.replace(/\s+/g, "").replace(/^\$/, "");
  const m = /^(\d{1,7})(?:[.,](\d{1,2}))?$/.exec(s);
  if (!m) return null;
  return Number(m[1]) * 100 + (m[2] ? Number(m[2].padEnd(2, "0")) : 0);
}

/** Whole non-negative number (no sign, no decimals), or null. */
function parseWhole(raw: string): number | null {
  return /^\d{1,9}$/.test(raw) ? Number(raw) : null;
}

function parseYesNo(raw: string): boolean | null {
  const v = raw.normalize("NFD").replace(/[\u0300-\u036f]/g, "").trim().toLowerCase();
  if (["si", "yes", "true", "1"].includes(v)) return true;
  if (["no", "false", "0"].includes(v)) return false;
  return null;
}

const CONTROL = /[\u0000-\u001f\u007f-\u009f]/g;

/** Cell text as shown/stored: formula-protection apostrophe removed, control characters and extra spaces gone. */
function cleanText(raw: string | undefined): string {
  return unprotectCsvText((raw ?? "").trim()).replace(CONTROL, " ").replace(/\s+/g, " ").trim();
}

/**
 * Reads the CSV and classifies every row against what the business already has. `byteLength` (when known) is checked against MAX_FILE_BYTES.
 * Duplicates are decided in file order: the first valid row claims its name/barcode, later rows with the same name are skipped, and a
 * repeated barcode is an error. A row with errors claims nothing.
 */
export function parseItemsCsv(text: string, existing: ExistingCatalog, byteLength?: number): ItemsParseResult {
  if ((byteLength ?? text.length) > MAX_FILE_BYTES) return { ok: false, error: "tooLarge" };
  const records = readCsvRecords(text);
  if (records.length === 0) return { ok: false, error: "empty" };

  const colIndex = new Map<ItemColumn, number>();
  records[0].forEach((h, i) => {
    const key = HEADER_TO_KEY.get(normalizeHeader(h));
    if (key && !colIndex.has(key)) colIndex.set(key, i);
  });
  const missing = ITEM_COLUMNS.filter((c) => c.required && !colIndex.has(c.key)).map((c) => c.key);
  if (missing.length > 0) return { ok: false, error: "headers", missing };

  const data = records.slice(1).filter((r) => r.some((c) => c.trim() !== ""));
  if (data.length === 0) return { ok: false, error: "empty" };
  if (data.length > MAX_ROWS) return { ok: false, error: "tooManyRows" };

  const cell = (r: string[], key: ItemColumn): string => cleanText(colIndex.has(key) ? r[colIndex.get(key)!] : "");

  const existingNames = new Set(existing.itemNames.map(normalizeName));
  const fileNames = new Set<string>();
  const takenBarcodes = new Set(existing.barcodes.map((b) => b.trim()));
  const knownCategories = new Set(existing.categoryNames.map(normalizeName));
  const knownSuppliers = new Set(existing.supplierNames.map(normalizeName));
  const newCategories = new Map<string, string>();
  const newSuppliers = new Map<string, string>();

  const rows: PreviewRow[] = [];
  data.forEach((r, i) => {
    const row = i + 1;
    const name = cell(r, "name");
    const errors: RowErrorCode[] = [];

    if (!name) errors.push("nameRequired");
    else if (name.length > NAME_MAX) errors.push("nameTooLong");

    // Same name (no case, no extra spaces) as an item that exists, or as an earlier VALID row of the file: skipped, not an error.
    if (name && name.length <= NAME_MAX) {
      const key = normalizeName(name);
      if (existingNames.has(key)) {
        rows.push({ status: "skip", row, name, reason: "exists" });
        return;
      }
      if (fileNames.has(key)) {
        rows.push({ status: "skip", row, name, reason: "duplicateInFile" });
        return;
      }
    }

    const category = cell(r, "category");
    if (!category) errors.push("categoryRequired");
    else if (category.length > CATEGORY_MAX) errors.push("categoryTooLong");

    const priceRaw = cell(r, "price");
    let priceCents = 0;
    if (!priceRaw) errors.push("priceRequired");
    else {
      const p = parseMoneyCents(priceRaw);
      if (p === null || p <= 0) errors.push("priceInvalid");
      else if (p > PRICE_MAX_CENTS) errors.push("priceTooHigh");
      else priceCents = p;
    }

    const description = cell(r, "description");
    if (description.length > DESCRIPTION_MAX) errors.push("descriptionTooLong");

    const optionalWhole = (key: ItemColumn, code: RowErrorCode): number | null => {
      const raw = cell(r, key);
      if (raw === "") return null;
      const n = parseWhole(raw);
      if (n === null || n > INT_MAX) { errors.push(code); return null; }
      return n;
    };
    const stock = optionalWhole("stock", "stockInvalid");
    const lowStockThreshold = optionalWhole("threshold", "thresholdInvalid");
    const parLevel = optionalWhole("par", "parInvalid");

    const costRaw = cell(r, "cost");
    let costCents: number | null = null;
    if (costRaw !== "") {
      const c = parseMoneyCents(costRaw);
      if (c === null) errors.push("costInvalid");
      else if (c > COST_MAX_CENTS) errors.push("costTooHigh");
      else costCents = c;
    }

    const barcode = cell(r, "barcode").replace(/\s+/g, "");
    if (barcode.length > BARCODE_MAX) errors.push("barcodeTooLong");
    else if (barcode && takenBarcodes.has(barcode)) errors.push("barcodeExists");

    const supplier = cell(r, "supplier");
    if (supplier.length > SUPPLIER_MAX) errors.push("supplierTooLong");

    const idRaw = cell(r, "id21");
    let idRequired = false;
    if (idRaw === "") errors.push("idRequired");
    else {
      const v = parseYesNo(idRaw);
      if (v === null) errors.push("idInvalid");
      else idRequired = v;
    }

    if (errors.length > 0) {
      rows.push({ status: "error", row, name, errors });
      return;
    }

    // The row is valid: it claims its name and barcode for the rest of the file.
    fileNames.add(normalizeName(name));
    if (barcode) takenBarcodes.add(barcode);

    const catKey = normalizeName(category);
    if (!knownCategories.has(catKey) && !newCategories.has(catKey)) newCategories.set(catKey, category);
    if (supplier) {
      const supKey = normalizeName(supplier);
      if (!knownSuppliers.has(supKey) && !newSuppliers.has(supKey)) newSuppliers.set(supKey, supplier);
    }

    rows.push({
      status: "create",
      row,
      item: {
        name, category, priceCents, description: description || null, stock, lowStockThreshold, parLevel, costCents,
        barcode: barcode || null, supplier: supplier || null, idRequired,
      },
      warnings: stock === 0 ? ["stockZero"] : [],
    });
  });

  const counts = {
    create: rows.filter((r) => r.status === "create").length,
    skip: rows.filter((r) => r.status === "skip").length,
    error: rows.filter((r) => r.status === "error").length,
  };
  return { ok: true, rows, newCategories: [...newCategories.values()], newSuppliers: [...newSuppliers.values()], counts };
}

/** Case/space-insensitive lookup key for a category or supplier name (same rule as the duplicate check). */
export const nameKey = normalizeName;
