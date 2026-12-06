/**
 * CSV cells for the dashboard exports (sales, metrics, inventory, analytics).
 *
 * Text is always quoted, inner quotes are doubled, and text that starts with `=`, `+`, `-`, `@`, a tab or a carriage
 * return gets a leading `'` so Excel / Sheets / Numbers read it as text and never as a formula (CSV injection:
 * a product, table or waiter name like `=HYPERLINK(...)` typed by a user would run when the owner opens the file).
 *
 * Numbers are different: they are written as numbers (unquoted, no apostrophe), negatives included. Pass a real
 * `number`, or `csvNumber(n, decimals)` when the column needs fixed decimals (money: 12.50, not 12.5).
 */

/** A number already formatted for a CSV cell (e.g. "12.50"). Build it with `csvNumber`. */
export interface CsvNumber {
  readonly csvNumber: string;
}

export type CsvCell = string | number | CsvNumber | null | undefined;

/** A number with fixed decimals, written unquoted. Non-finite values become an empty cell. */
export function csvNumber(value: number | null | undefined, decimals = 2): CsvNumber {
  return { csvNumber: typeof value === "number" && Number.isFinite(value) ? value.toFixed(decimals) : "" };
}

const FORMULA_START = /^[=+\-@\t\r]/;

/** One cell, ready to join with commas. */
export function csvCell(value: CsvCell): string {
  if (value === null || value === undefined) return '""';
  if (typeof value === "number") return Number.isFinite(value) ? String(value) : "";
  if (typeof value === "object") return value.csvNumber;
  const safe = FORMULA_START.test(value) ? `'${value}` : value;
  return `"${safe.replace(/"/g, '""')}"`;
}

/** One line (no line break at the end). */
export function csvRow(cells: readonly CsvCell[]): string {
  return cells.map(csvCell).join(",");
}

/** The whole file: UTF-8 BOM (Excel reads accents) + CRLF-separated lines. */
export function csvDocument(lines: readonly (readonly CsvCell[])[]): string {
  return "﻿" + lines.map(csvRow).join("\r\n");
}
