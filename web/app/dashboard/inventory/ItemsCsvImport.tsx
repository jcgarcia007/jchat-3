"use client";

/**
 * JChat 3.0 — Inventory: bulk creation of NEW items from a CSV (WEB-INV1).
 *
 * 1. "Download full template" (lib/inventoryItemsCsv.ts → lib/csv.ts format).
 * 2. "Choose items CSV": reads the file, reads the business's CURRENT catalog (items, categories, suppliers; paginated, so the duplicate check
 *    never misses an item past row 1000) and shows a PREVIEW. Nothing is written until the owner confirms.
 * 3. Confirm: categories → suppliers → items (chunks of 25; if a chunk fails, row by row, so every failure is reported on its own row) →
 *    initial-stock movements → costs. Everything runs in the browser with the owner's session (RLS; no service key). There is no transaction
 *    from the browser: the final report says exactly what was created and what was not. ADD ONLY: existing items are never modified.
 * New items are created HIDDEN (is_published = false, is_available = true): the owner reviews and publishes them from Menu.
 */

import { useRef, useState } from "react";
import { useLocale, useTranslations } from "next-intl";
import { IconAlertCircle, IconCheck, IconDownload, IconFileImport, IconX } from "@tabler/icons-react";
import { supabase, isSupabaseConfigured } from "@/lib/supabase";
import type { Database } from "@/lib/database.types";
import {
  MAX_FILE_BYTES, MAX_ROWS, buildItemsTemplate, matchInsertedIds, nameKey, parseItemsCsv, templateHeaders,
  type ExistingCatalog, type ItemColumn, type ItemsPreview, type NewItem,
} from "@/lib/inventoryItemsCsv";

type MenuItemInsert = Database["public"]["Tables"]["menu_items"]["Insert"];
type CatRow = { id: string; name: string; name_alt: string | null; sort: number };
type SupRow = { id: string; name: string };
type Loaded = { preview: ItemsPreview; fileName: string; categories: CatRow[]; suppliers: SupRow[] };
type FailedRow = { row: number; name: string; reason: string };
type Report = { created: number; skipped: number; errors: number; failed: FailedRow[]; costFailed: string[]; movementFailed: string[]; categoryNames: string[] };

const CHUNK = 25;
const PAGE = 1000;
const MAX_PAGES = 50;

const BTN: React.CSSProperties = {
  display: "inline-flex", alignItems: "center", gap: 6, padding: "9px 16px", borderRadius: "var(--db-radius)", border: "none",
  fontSize: 13, fontWeight: 600, cursor: "pointer", fontFamily: "inherit",
};
const TH: React.CSSProperties = {
  textAlign: "left", padding: "6px 10px", borderBottom: "1px solid var(--db-border)", background: "var(--db-bg-elevated)",
  fontSize: 11, fontWeight: 700, color: "var(--db-text-secondary)", position: "sticky", top: 0, whiteSpace: "nowrap",
};
const TD: React.CSSProperties = { padding: "6px 10px", borderBottom: "1px solid var(--db-border)", fontSize: 12, verticalAlign: "top" };

function downloadText(content: string, filename: string) {
  const url = URL.createObjectURL(new Blob([content], { type: "text/csv;charset=utf-8;" }));
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
}

/** Every row of a query (PostgREST returns at most 1000 per request): `page(from, to)` runs the query for that range. */
async function fetchAll<T>(page: (from: number, to: number) => PromiseLike<{ data: unknown[] | null; error: { message: string } | null }>): Promise<T[]> {
  const out: T[] = [];
  for (let n = 0; n < MAX_PAGES; n++) {
    const { data, error } = await page(n * PAGE, n * PAGE + PAGE - 1);
    if (error) throw new Error(error.message);
    const rows = (data ?? []) as T[];
    out.push(...rows);
    if (rows.length < PAGE) return out;
  }
  throw new Error("too many rows");
}

export default function ItemsCsvImport({ businessId, onImported }: { businessId: string | null; onImported: () => void }) {
  const t = useTranslations("inventoryBulk");
  const locale = useLocale();
  const fileRef = useRef<HTMLInputElement>(null);
  const [busy, setBusy] = useState<"reading" | "writing" | null>(null);
  const [progress, setProgress] = useState({ done: 0, total: 0 });
  const [error, setError] = useState<string | null>(null);
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [report, setReport] = useState<Report | null>(null);

  const money = (cents: number) => (cents / 100).toLocaleString(locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const demo = !isSupabaseConfigured;

  function downloadTemplate() {
    downloadText(buildItemsTemplate(locale), locale === "es" ? "plantilla_articulos.csv" : "items_template.csv");
  }

  async function onFile(e: React.ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    if (fileRef.current) fileRef.current.value = ""; // the same file can be chosen again
    if (!file) return;
    setError(null);
    setReport(null);
    setLoaded(null);
    if (!businessId) { setError(t("noBusiness")); return; }
    if (file.size > MAX_FILE_BYTES) { setError(t("fileTooLarge", { max: MAX_FILE_BYTES / 1024 / 1024 })); return; }

    setBusy("reading");
    try {
      const text = await file.text();
      const [items, categories, suppliers] = await Promise.all([
        fetchAll<{ name: string; barcode: string | null }>((a, b) => supabase.from("menu_items").select("id, name, barcode").eq("business_id", businessId).order("id").range(a, b)),
        fetchAll<CatRow>((a, b) => supabase.from("menu_categories").select("id, name, name_alt, sort").eq("business_id", businessId).order("id").range(a, b)),
        fetchAll<SupRow>((a, b) => supabase.from("suppliers").select("id, name").eq("business_id", businessId).order("id").range(a, b)),
      ]).catch((err: unknown) => { throw new Error(t("catalogError", { msg: err instanceof Error ? err.message : String(err) })); });

      const existing: ExistingCatalog = {
        itemNames: items.map((i) => i.name),
        barcodes: items.map((i) => i.barcode).filter((b): b is string => !!b),
        categoryNames: categories.flatMap((c) => (c.name_alt ? [c.name, c.name_alt] : [c.name])),
        supplierNames: suppliers.map((s) => s.name),
      };
      const result = parseItemsCsv(text, existing, file.size);
      if (!result.ok) {
        if (result.error === "headers") {
          const labels = new Map(templateHeaders(locale).map((h, i) => [i, h]));
          const order: ItemColumn[] = ["name", "category", "price", "description", "stock", "threshold", "par", "cost", "barcode", "supplier", "id21"];
          setError(t("fileError.headers", { columns: (result.missing ?? []).map((c) => labels.get(order.indexOf(c))).join(", ") }));
        } else {
          setError(t(`fileError.${result.error}`, { max: MAX_ROWS }));
        }
        return;
      }
      setLoaded({ preview: result, fileName: file.name, categories, suppliers });
    } catch (err: unknown) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(null);
    }
  }

  function reasonOf(err: { code?: string; message?: string } | null): string {
    if (err?.code === "23505") return t("writeError.duplicate");
    if (err?.code === "42501") return t("writeError.permission");
    return err?.message ?? t("writeError.generic");
  }

  async function confirm() {
    if (!loaded || !businessId || busy) return;
    const { preview, categories, suppliers } = loaded;
    const toCreate = preview.rows.flatMap((r) => (r.status === "create" ? [r] : []));
    const failed: FailedRow[] = [];
    const costFailed: string[] = [];
    const movementFailed: string[] = [];
    setBusy("writing");
    setError(null);
    setProgress({ done: 0, total: toCreate.length });

    try {
      // 1. Categories (unpublished) and suppliers that do not exist yet, so the same-business RLS checks of menu_items pass.
      const categoryId = new Map<string, string>();
      for (const c of categories) { categoryId.set(nameKey(c.name), c.id); if (c.name_alt) categoryId.set(nameKey(c.name_alt), c.id); }
      const categoryFailed = new Map<string, string>();
      let sort = categories.reduce((m, c) => Math.max(m, c.sort), 0);
      for (const name of preview.newCategories) {
        sort += 1;
        const { data, error: err } = await supabase
          .from("menu_categories")
          .insert({ business_id: businessId, name, sort, is_published: false })
          .select("id")
          .single();
        if (err || !data) categoryFailed.set(nameKey(name), t("writeError.category", { name, msg: reasonOf(err) }));
        else categoryId.set(nameKey(name), (data as { id: string }).id);
      }

      const supplierId = new Map<string, string>();
      for (const s of suppliers) supplierId.set(nameKey(s.name), s.id);
      const supplierFailed = new Map<string, string>();
      for (const name of preview.newSuppliers) {
        const { data, error: err } = await supabase.from("suppliers").insert({ business_id: businessId, name }).select("id").single();
        if (err || !data) supplierFailed.set(nameKey(name), t("writeError.supplier", { name, msg: reasonOf(err) }));
        else supplierId.set(nameKey(name), (data as { id: string }).id);
      }

      // 2. Items, row by row in the report. Rows whose category/supplier could not be created are not attempted.
      type Ready = { row: number; item: NewItem; payload: MenuItemInsert };
      const ready: Ready[] = [];
      for (const r of toCreate) {
        const cKey = nameKey(r.item.category);
        const sKey = r.item.supplier ? nameKey(r.item.supplier) : null;
        if (categoryFailed.has(cKey)) { failed.push({ row: r.row, name: r.item.name, reason: categoryFailed.get(cKey)! }); continue; }
        if (sKey && supplierFailed.has(sKey)) { failed.push({ row: r.row, name: r.item.name, reason: supplierFailed.get(sKey)! }); continue; }
        const payload: MenuItemInsert = {
          business_id: businessId,
          category_id: categoryId.get(cKey) as string,
          name: r.item.name,
          description: r.item.description,
          price_cents: r.item.priceCents,
          stock_count: r.item.stock,
          par_level: r.item.parLevel,
          barcode: r.item.barcode,
          supplier_id: sKey ? supplierId.get(sKey) ?? null : null,
          id_required: r.item.idRequired,
          is_published: false,
          is_available: true,
        };
        if (r.item.lowStockThreshold !== null) payload.low_stock_threshold = r.item.lowStockThreshold; // otherwise the table's default
        ready.push({ row: r.row, item: r.item, payload });
      }

      const created: { id: string; row: number; item: NewItem }[] = [];
      let done = failed.length;
      setProgress({ done, total: toCreate.length });
      for (let i = 0; i < ready.length; i += CHUNK) {
        const chunk = ready.slice(i, i + CHUNK);
        const { data, error: err } = await supabase.from("menu_items").insert(chunk.map((c) => c.payload)).select("id, name");
        if (!err) {
          // The request succeeded, so the rows EXIST: never insert them again. Pair returned rows with sent rows by name (RETURNING order is
          // not guaranteed); any row that cannot be paired is reported, not retried, and gets no cost/stock movement (it could go to another item).
          const ids = matchInsertedIds(chunk.map((c) => c.item.name), (data ?? []) as { id: string; name: string }[]);
          chunk.forEach((c, k) => {
            const id = ids[k];
            if (id) created.push({ id, row: c.row, item: c.item });
            else failed.push({ row: c.row, name: c.item.name, reason: t("writeError.unlinked") });
          });
        } else {
          // One request is atomic: if it returned an error nothing of the chunk was written, so retry each row alone to find the culprit.
          for (const c of chunk) {
            const { data: one, error: oneErr } = await supabase.from("menu_items").insert(c.payload).select("id, name");
            if (oneErr) { failed.push({ row: c.row, name: c.item.name, reason: reasonOf(oneErr) }); continue; }
            const id = matchInsertedIds([c.item.name], (one ?? []) as { id: string; name: string }[])[0];
            if (id) created.push({ id, row: c.row, item: c.item });
            else failed.push({ row: c.row, name: c.item.name, reason: t("writeError.unlinked") });
          }
        }
        done += chunk.length;
        setProgress({ done, total: toCreate.length });
      }

      // 3. Initial-stock movements (same as "Add a product") and costs (same table the Menu form writes). Non-fatal: the items exist.
      const withStock = created.filter((c) => (c.item.stock ?? 0) > 0);
      for (let i = 0; i < withStock.length; i += CHUNK) {
        const chunk = withStock.slice(i, i + CHUNK);
        const { error: err } = await supabase.from("stock_movements").insert(
          chunk.map((c) => ({ menu_item_id: c.id, business_id: businessId, delta: c.item.stock as number, reason: t("initialStockReason") })),
        );
        if (err) movementFailed.push(...chunk.map((c) => c.item.name));
      }
      const withCost = created.filter((c) => c.item.costCents !== null);
      for (let i = 0; i < withCost.length; i += CHUNK) {
        const chunk = withCost.slice(i, i + CHUNK);
        const { error: err } = await supabase
          .from("menu_item_costs")
          .upsert(chunk.map((c) => ({ menu_item_id: c.id, business_id: businessId, cost_cents: c.item.costCents })), { onConflict: "menu_item_id" });
        if (err) costFailed.push(...chunk.map((c) => c.item.name));
      }

      setReport({
        created: created.length,
        skipped: preview.counts.skip,
        errors: preview.counts.error + failed.length,
        failed: failed.sort((a, b) => a.row - b.row),
        costFailed,
        movementFailed,
        categoryNames: preview.newCategories.filter((n) => !categoryFailed.has(nameKey(n))),
      });
      setLoaded(null);
      onImported();
    } catch (err: unknown) {
      setError(t("unexpected", { msg: err instanceof Error ? err.message : String(err) }));
    } finally {
      setBusy(null);
    }
  }

  const statusText = (r: ItemsPreview["rows"][number]): string => {
    if (r.status === "create") return t("status.create");
    if (r.status === "skip") return r.reason === "exists" ? t("status.skipExists") : t("status.skipDuplicate");
    return t("status.error", { reasons: r.errors.map((c) => t(`errors.${c}`)).join("; ") });
  };
  const statusColor = (s: "create" | "skip" | "error") =>
    s === "create" ? "var(--db-success)" : s === "skip" ? "var(--db-text-tertiary)" : "var(--db-danger)";

  return (
    <div>
      <p style={{ fontSize: 13, color: "var(--db-text-secondary)", margin: "0 0 8px" }}>{t("description")}</p>
      <p style={{ fontSize: 12, color: "var(--db-text-tertiary)", margin: "0 0 14px" }}>{t("rules", { max: MAX_ROWS })}</p>

      <div style={{ display: "flex", alignItems: "center", gap: 12, flexWrap: "wrap" }}>
        <button type="button" onClick={downloadTemplate} style={{ ...BTN, background: "var(--db-bg-elevated)", color: "var(--db-text-secondary)" }}>
          <IconDownload size={14} />
          {t("downloadTemplate")}
        </button>
        <label style={{ ...BTN, background: "var(--db-accent)", color: "var(--db-accent-text)", opacity: busy || demo ? 0.7 : 1, cursor: busy || demo ? "not-allowed" : "pointer" }}>
          <IconFileImport size={14} />
          {busy === "reading" ? t("reading") : t("chooseFile")}
          <input ref={fileRef} type="file" accept=".csv,text/csv" style={{ display: "none" }} disabled={!!busy || demo} onChange={(e) => void onFile(e)} />
        </label>
        {demo && <span style={{ fontSize: 12, color: "var(--db-text-tertiary)" }}>{t("demoNote")}</span>}
      </div>

      {error && (
        <div role="alert" style={{ display: "flex", gap: 8, alignItems: "flex-start", marginTop: 14, padding: "10px 12px", borderRadius: "var(--db-radius)", background: "rgba(239,68,68,0.1)", color: "var(--db-danger)", fontSize: 13 }}>
          <IconAlertCircle size={16} style={{ flexShrink: 0, marginTop: 1 }} />
          <span>{error}</span>
        </div>
      )}

      {loaded && (
        <div style={{ marginTop: 18 }}>
          <div style={{ fontSize: 13, fontWeight: 700, color: "var(--db-text-primary)", marginBottom: 6 }}>{t("previewTitle", { file: loaded.fileName })}</div>
          <p role="status" style={{ fontSize: 13, margin: "0 0 6px", color: "var(--db-text-primary)" }}>
            {t("summary", { create: loaded.preview.counts.create, skip: loaded.preview.counts.skip, error: loaded.preview.counts.error })}
          </p>
          {loaded.preview.counts.error > 0 && (
            <p style={{ fontSize: 12, margin: "0 0 6px", color: "var(--db-warning)" }}>{t("errorRowsNote")}</p>
          )}
          {loaded.preview.newCategories.length > 0 && (
            <p style={{ fontSize: 12, margin: "0 0 4px", color: "var(--db-text-secondary)" }}>{t("newCategories", { list: loaded.preview.newCategories.join(", ") })}</p>
          )}
          {loaded.preview.newSuppliers.length > 0 && (
            <p style={{ fontSize: 12, margin: "0 0 4px", color: "var(--db-text-secondary)" }}>{t("newSuppliers", { list: loaded.preview.newSuppliers.join(", ") })}</p>
          )}
          <p style={{ fontSize: 12, margin: "0 0 10px", color: "var(--db-text-tertiary)" }}>{t("hiddenNote")}</p>

          <div style={{ maxHeight: 380, overflow: "auto", border: "1px solid var(--db-border)", borderRadius: "var(--db-radius)" }}>
            <table style={{ borderCollapse: "collapse", width: "100%", color: "var(--db-text-primary)" }}>
              <thead>
                <tr>
                  <th style={TH}>{t("cols.row")}</th>
                  <th style={TH}>{t("cols.name")}</th>
                  <th style={TH}>{t("cols.category")}</th>
                  <th style={{ ...TH, textAlign: "right" }}>{t("cols.price")}</th>
                  <th style={{ ...TH, textAlign: "right" }}>{t("cols.stock")}</th>
                  <th style={TH}>{t("cols.id21")}</th>
                  <th style={TH}>{t("cols.status")}</th>
                </tr>
              </thead>
              <tbody>
                {loaded.preview.rows.map((r) => (
                  <tr key={r.row} style={{ opacity: r.status === "skip" ? 0.65 : 1 }}>
                    <td style={TD}>{r.row}</td>
                    <td style={TD}>{r.status === "create" ? r.item.name : r.name}</td>
                    <td style={TD}>{r.status === "create" ? r.item.category : ""}</td>
                    <td style={{ ...TD, textAlign: "right" }}>{r.status === "create" ? money(r.item.priceCents) : ""}</td>
                    <td style={{ ...TD, textAlign: "right" }}>{r.status === "create" ? (r.item.stock === null ? t("noStockControl") : r.item.stock) : ""}</td>
                    <td style={TD}>{r.status === "create" ? (r.item.idRequired ? t("yes") : t("no")) : ""}</td>
                    <td style={{ ...TD, color: statusColor(r.status) }}>
                      {statusText(r)}
                      {r.status === "create" && r.warnings.includes("stockZero") && (
                        <div style={{ color: "var(--db-warning)" }}>{t("warnings.stockZero")}</div>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div style={{ display: "flex", gap: 10, marginTop: 12, alignItems: "center", flexWrap: "wrap" }}>
            <button
              type="button"
              onClick={() => void confirm()}
              disabled={busy === "writing" || loaded.preview.counts.create === 0}
              style={{ ...BTN, background: "var(--db-accent)", color: "var(--db-accent-text)", opacity: busy === "writing" || loaded.preview.counts.create === 0 ? 0.6 : 1, cursor: busy === "writing" || loaded.preview.counts.create === 0 ? "not-allowed" : "pointer" }}
            >
              <IconCheck size={14} />
              {busy === "writing" ? t("creating", { done: progress.done, total: progress.total }) : t("confirm", { count: loaded.preview.counts.create })}
            </button>
            <button type="button" onClick={() => setLoaded(null)} disabled={busy === "writing"} style={{ ...BTN, background: "var(--db-bg-elevated)", color: "var(--db-text-secondary)" }}>
              <IconX size={14} />
              {t("cancel")}
            </button>
            {loaded.preview.counts.create === 0 && <span style={{ fontSize: 12, color: "var(--db-text-tertiary)" }}>{t("nothingToCreate")}</span>}
          </div>
        </div>
      )}

      {report && (
        <div role="status" style={{ marginTop: 16, padding: "12px 14px", borderRadius: "var(--db-radius)", background: "var(--db-bg-elevated)", fontSize: 13, color: "var(--db-text-primary)" }}>
          <div style={{ fontWeight: 700 }}>{t("report", { created: report.created, skipped: report.skipped, errors: report.errors })}</div>
          {report.created > 0 && <div style={{ marginTop: 4, color: "var(--db-text-secondary)" }}>{t("reviewAndPublish")}</div>}
          {report.categoryNames.length > 0 && <div style={{ marginTop: 4, color: "var(--db-text-secondary)" }}>{t("categoriesCreated", { list: report.categoryNames.join(", ") })}</div>}
          {report.failed.length > 0 && (
            <div style={{ marginTop: 8 }}>
              <div style={{ color: "var(--db-danger)", fontWeight: 600 }}>{t("reportFailed", { count: report.failed.length })}</div>
              <ul style={{ margin: "4px 0 0", paddingLeft: 18, fontSize: 12 }}>
                {report.failed.map((f) => <li key={f.row}>{t("failedRow", { row: f.row, name: f.name, reason: f.reason })}</li>)}
              </ul>
            </div>
          )}
          {report.costFailed.length > 0 && <div style={{ marginTop: 6, color: "var(--db-warning)" }}>{t("costFailed", { list: report.costFailed.join(", ") })}</div>}
          {report.movementFailed.length > 0 && <div style={{ marginTop: 6, color: "var(--db-warning)" }}>{t("movementFailed", { list: report.movementFailed.join(", ") })}</div>}
        </div>
      )}
    </div>
  );
}
