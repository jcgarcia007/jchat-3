/**
 * Reading the inventory CSV (bulk stock import).
 *
 * Reads what the inventory itself exports (lib/csv.ts: UTF-8 BOM, every text cell quoted, CRLF lines, translated headers, a leading
 * apostrophe on text that starts with a formula character) as well as the plain template (`name,stock`).
 *
 * - A real reader, by states: quoted cells may hold commas, doubled quotes ("") and line breaks.
 * - Headers: any case, quoted or not, with or without BOM. Name: `name`, `product`, `producto` (the export's labels in English and Spanish).
 *   Stock: `stock`, `stock_count`. Which columns are imported does not change: only name and stock.
 * - The exporter writes `'=x` for a name that starts with `=`, `+`, `-` or `@`; on import that apostrophe is removed (only when the next
 *   character is one of those four) so the name matches the product again.
 */

export interface InventoryCsvRow {
  name: string;
  stock: number;
}

const NAME_HEADERS = ["name", "product", "producto"];
const STOCK_HEADERS = ["stock", "stock_count"];

/** The whole text as records of cells. Blank lines are dropped. A quote that never closes takes the rest of the file as its cell. */
export function readCsvRecords(input: string): string[][] {
  const text = input.charCodeAt(0) === 0xfeff ? input.slice(1) : input;
  const records: string[][] = [];
  let record: string[] = [];
  let cell = "";
  let inQuotes = false;
  let hadContent = false; // something (even an empty quoted cell) was seen on this line

  const endCell = () => { record.push(cell); cell = ""; };
  const endRecord = () => {
    endCell();
    if (hadContent || record.some((c) => c !== "")) records.push(record);
    record = [];
    hadContent = false;
  };

  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') { cell += '"'; i++; } else { inQuotes = false; }
      } else {
        cell += ch;
      }
    } else if (ch === '"') {
      inQuotes = true;
      hadContent = true;
    } else if (ch === ",") {
      hadContent = true;
      endCell();
    } else if (ch === "\r" || ch === "\n") {
      if (ch === "\r" && text[i + 1] === "\n") i++;
      endRecord();
    } else {
      cell += ch;
    }
  }
  if (cell !== "" || record.length > 0 || hadContent) endRecord();
  return records;
}

/** Removes the exporter's protective apostrophe: `'=x`, `'+x`, `'-x`, `'@x` → `=x`, `+x`, `-x`, `@x`. */
export function unprotectCsvText(value: string): string {
  return value.length > 1 && value[0] === "'" && "=+-@".includes(value[1]) ? value.slice(1) : value;
}

/** Rows of `{ name, stock }` from the file; empty when the headers are not recognised or there is nothing to read. */
export function parseInventoryCsv(text: string): InventoryCsvRow[] {
  const records = readCsvRecords(text);
  if (records.length < 2) return [];

  const headers = records[0].map((h) => h.trim().toLowerCase());
  const nameIdx = headers.findIndex((h) => NAME_HEADERS.includes(h));
  const stockIdx = headers.findIndex((h) => STOCK_HEADERS.includes(h));
  if (nameIdx === -1 || stockIdx === -1) return [];

  const rows: InventoryCsvRow[] = [];
  for (let i = 1; i < records.length; i++) {
    const cols = records[i];
    const name = unprotectCsvText((cols[nameIdx] ?? "").trim());
    const stock = parseInt((cols[stockIdx] ?? "0").trim(), 10);
    if (name && !Number.isNaN(stock)) rows.push({ name, stock });
  }
  return rows;
}
