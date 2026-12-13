"use client";

/**
 * THE QR window of the panel, for tables (Mesas and Salas) and rooms. Preview, style / background / logo, downloads, share, print
 * and "Change QR". Tokens: --db-* only (the QR itself is black on white by design).
 */

import { useEffect, useId, useRef, useState } from "react";
import { useTranslations } from "next-intl";
import { IconX, IconDownload, IconCopy, IconCheck, IconPrinter, IconShare, IconRefresh, IconLoader2 } from "@tabler/icons-react";
import { supabase, isSupabaseConfigured } from "@/lib/supabase";
import { untypedDb } from "@/lib/untypedDb"; // regenerate_table_qr_token (migration 295) is not in the generated types
import { escapeHtml } from "@/lib/escapeHtml";
import { QR_BACKGROUNDS, QR_STYLES, qrFileName, qrSvg, type QrLogoChoice, type QrOptions } from "@/lib/qrRender";
import { confirmedTableAddress } from "@/lib/tableAddress";
import { dataUrlToBlob, qrCardPdf, qrLetterPdf, qrPngDataUrl, roomQrUrl, saveBlob, tableQrUrl, type QrPrintItem } from "@/services/qr";
import { chosenLogo, QrImage, useQrLogos, type QrVenue } from "./qrShared";

export type QrTarget =
  | { kind: "table"; id: string; label: string; qrToken: string; shortCode: string | null }
  | { kind: "room"; id: string; name: string };

export interface QrModalProps {
  target: QrTarget;
  venue: QrVenue;
  opts: QrOptions;
  onOpts: (next: QrOptions) => void;
  onClose: () => void;
  /** A table's QR was changed: the new token and short code. */
  onTableChanged?: (tableId: string, qrToken: string, shortCode: string) => void;
  /** A room's QR was changed. */
  onRoomChanged?: (roomId: string, qrToken: string) => void;
}

export function QrModal({ target, venue, opts, onOpts, onClose, onTableChanged, onRoomChanged }: QrModalProps) {
  const t = useTranslations("dashboardQr");
  const titleId = useId();
  const dialogRef = useRef<HTMLDivElement>(null);
  const logos = useQrLogos(venue.logo_url);
  const logo = chosenLogo(opts, logos);

  const [table, setTable] = useState(target.kind === "table" ? { qrToken: target.qrToken, shortCode: target.shortCode } : null);
  // Without Supabase (demo mode) there is no token to fetch.
  const [roomToken, setRoomToken] = useState<string | null>(target.kind === "room" && !isSupabaseConfigured ? `demo-${target.id}` : null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [busy, setBusy] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [changing, setChanging] = useState(false);

  const name = target.kind === "table" ? target.label : target.name;
  const title = target.kind === "table" ? t("tableTitle", { table: target.label }) : target.name;
  const url = table ? tableQrUrl(table.qrToken) : roomToken ? roomQrUrl(roomToken) : null;
  // The readable address is asked to the door before it is shown; the answer is tagged with what it was asked for, so a changed QR
  // never shows the previous address.
  const [confirmed, setConfirmed] = useState<{ key: string; address: string | null } | null>(null);
  const addressKey = table?.shortCode ? `${table.qrToken}:${table.shortCode}` : null;
  const address = confirmed && confirmed.key === addressKey ? confirmed.address : null;
  const ready = !!url && logos.ready;
  const fileName = qrFileName(venue.name, name);
  const item: QrPrintItem | null = url ? { url, venue: venue.name, name: title, fileName, address } : null;

  const tableLabel = target.kind === "table" ? target.label : null;
  const tableToken = table?.qrToken ?? null;
  const tableCode = table?.shortCode ?? null;
  const { subdomain, slug } = venue;
  useEffect(() => {
    if (tableLabel === null || !tableToken || !tableCode || !isSupabaseConfigured) return;
    let active = true;
    const door = async (args: { p_venue: string; p_label: string; p_code: string }) => (await supabase.rpc("resolve_venue_entry", args)).data;
    void confirmedTableAddress(door, subdomain, slug, tableLabel, tableCode, tableToken).then((found) => {
      if (active) setConfirmed({ key: `${tableToken}:${tableCode}`, address: found });
    });
    return () => {
      active = false;
    };
  }, [tableLabel, tableToken, tableCode, subdomain, slug]);

  // qr_token of a room is not readable from the table (S1 lockdown): fetched by the owner through an RPC.
  const roomId = target.kind === "room" ? target.id : null;
  useEffect(() => {
    if (!roomId || !isSupabaseConfigured) return;
    let active = true;
    void supabase.rpc("get_room_qr_token", { p_room_id: roomId }).then(({ data, error: rpcErr }) => {
      if (!active) return;
      if (rpcErr || typeof data !== "string") setError(t("fetchError"));
      else setRoomToken(data);
    });
    return () => {
      active = false;
    };
  }, [roomId, t]);

  // Focus stays inside, Escape closes, focus goes back to the opener.
  const closeRef = useRef(onClose);
  useEffect(() => {
    closeRef.current = onClose;
  }, [onClose]);
  useEffect(() => {
    const opener = document.activeElement as HTMLElement | null;
    dialogRef.current?.focus();
    function onKey(e: KeyboardEvent) {
      if (e.key === "Escape") {
        closeRef.current();
        return;
      }
      if (e.key !== "Tab" || !dialogRef.current) return;
      const items = Array.from(dialogRef.current.querySelectorAll<HTMLElement>("button:not([disabled]), [href], input, [tabindex='0']"));
      if (!items.length) return;
      const first = items[0];
      const last = items[items.length - 1];
      const inside = dialogRef.current.contains(document.activeElement) && document.activeElement !== dialogRef.current;
      if (e.shiftKey && (!inside || document.activeElement === first)) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && (!inside || document.activeElement === last)) {
        e.preventDefault();
        first.focus();
      }
    }
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("keydown", onKey);
      opener?.focus?.();
    };
  }, []);

  async function run(job: () => Promise<void>) {
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      await job();
    } catch {
      setError(t("fileError"));
    } finally {
      setBusy(false);
    }
  }

  const downloadPng = () => run(async () => saveBlob(await dataUrlToBlob(await qrPngDataUrl(url!, opts, logo)), `${fileName}.png`));
  const downloadSvg = () => run(async () => saveBlob(new Blob([qrSvg(url!, opts, logo)], { type: "image/svg+xml;charset=utf-8" }), `${fileName}.svg`));
  const downloadCard = () => run(async () => saveBlob(await qrCardPdf(item!, opts, logo, { cta: t("cta") }), `${fileName}-card.pdf`));
  const downloadLetter = () => run(async () => saveBlob(await qrLetterPdf(item!, opts, logo, { cta: t("cta") }), `${fileName}-letter.pdf`));

  async function copyLink() {
    try {
      await navigator.clipboard.writeText(url!);
      setCopied(true);
      setTimeout(() => setCopied(false), 1500);
    } catch {
      setError(t("copyError"));
    }
  }

  async function share() {
    setError(null);
    setNotice(null);
    if (!navigator.share) {
      await copyLink();
      setNotice(t("shareFallback"));
      return;
    }
    try {
      const file = new File([await dataUrlToBlob(await qrPngDataUrl(url!, opts, logo))], `${fileName}.png`, { type: "image/png" });
      const data: ShareData = { title, url: url! };
      if (navigator.canShare?.({ ...data, files: [file] })) data.files = [file];
      await navigator.share(data);
    } catch (e) {
      if ((e as { name?: string } | null)?.name !== "AbortError") {
        await copyLink();
        setNotice(t("shareFallback"));
      }
    }
  }

  function print() {
    // Opened in the click, filled after: a window opened after an await is blocked.
    const w = window.open("", "_blank", "width=520,height=700");
    if (!w) {
      setError(t("popupBlocked"));
      return;
    }
    void run(async () => {
      const png = await qrPngDataUrl(url!, { ...opts, background: "white" }, logo);
      const heading = escapeHtml(title);
      w.document.write(
        `<!doctype html><title>${heading}</title><body style="margin:0;display:flex;flex-direction:column;align-items:center;justify-content:center;min-height:100vh;font-family:system-ui;text-align:center"><p style="margin:0">${escapeHtml(venue.name)}</p><h2>${heading}</h2><img src="${png}" alt="" style="width:320px;height:320px"><p>${escapeHtml(t("cta"))}</p></body>`,
      );
      w.document.close();
      // No inline <script> inside the popup (it inherits our CSP): wait for the image and print from here.
      await w.document.querySelector("img")?.decode();
      w.focus();
      w.print();
    });
  }

  async function changeQr() {
    setChanging(true);
    setError(null);
    setNotice(null);
    try {
      if (target.kind === "table") {
        const { data, error: rpcErr } = await untypedDb.rpc("regenerate_table_qr_token", { p_table_id: target.id });
        const next = data as { qr_token?: string; short_code?: string } | null;
        if (rpcErr || !next?.qr_token || !next.short_code) {
          setError(rpcErr?.message.includes("table_inactive") ? t("changeInactive") : rpcErr?.message.includes("not_owner") ? t("changeNoPermission") : t("changeError"));
          return;
        }
        setTable({ qrToken: next.qr_token, shortCode: next.short_code });
        onTableChanged?.(target.id, next.qr_token, next.short_code);
      } else if (!isSupabaseConfigured) {
        setRoomToken(`demo-${target.id}-${Date.now().toString(16).slice(-8)}`);
      } else {
        const { data, error: rpcErr } = await supabase.rpc("regenerate_room_qr_token", { _room_id: target.id });
        if (rpcErr || typeof data !== "string") {
          setError(rpcErr?.message.includes("not_authorized") ? t("changeNoPermission") : t("changeError"));
          return;
        }
        setRoomToken(data);
        onRoomChanged?.(target.id, data);
      }
      setNotice(t("changed"));
    } catch {
      setError(t("changeError"));
    } finally {
      setChanging(false);
      setConfirming(false);
    }
  }

  const logoChoices: QrLogoChoice[] = venue.logo_url ? ["none", "jchat", "venue"] : ["none", "jchat"];
  const disabled = !ready || busy || changing;

  return (
    <div
      onClick={(e) => e.target === e.currentTarget && onClose()}
      style={{ position: "fixed", inset: 0, background: "rgba(0,0,0,0.55)", zIndex: 200, display: "flex", alignItems: "center", justifyContent: "center", padding: "12px" }}
    >
      <div
        ref={dialogRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        tabIndex={-1}
        style={{ width: "100%", maxWidth: "420px", maxHeight: "calc(100dvh - 24px)", overflowY: "auto", background: "var(--db-bg-surface)", border: "1px solid var(--db-border)", borderRadius: "var(--db-radius-card)", padding: "18px", display: "flex", flexDirection: "column", gap: "12px", outline: "none" }}
      >
        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: "8px" }}>
          <h2 id={titleId} style={{ fontSize: "16px", fontWeight: 800, margin: 0, color: "var(--db-text-primary)", overflowWrap: "anywhere" }}>{title}</h2>
          <button type="button" onClick={onClose} aria-label={t("close")} style={{ ...btn, padding: "6px", flexShrink: 0 }}>
            <IconX size={18} />
          </button>
        </div>

        <div style={{ display: "flex", justifyContent: "center", alignItems: "center", background: "#ffffff", borderRadius: "12px", padding: "8px", minHeight: "240px" }}>
          {ready ? <QrImage url={url} opts={opts} logo={logo} size={240} alt={t("qrAlt", { name })} /> : !error && <IconLoader2 size={28} className="spin" aria-label={t("loading")} />}
        </div>

        {target.kind === "table" && <p style={{ ...hint, color: "var(--db-text-secondary)" }}>{t("tableHint", { table: target.label })}</p>}
        {url && <p data-testid="qr-link" style={{ ...hint, fontFamily: "monospace", wordBreak: "break-all" }}>{url}</p>}
        {address && (
          <p style={{ ...hint, wordBreak: "break-all" }}>
            {t("readableAddress")}: <strong data-testid="qr-address" style={{ color: "var(--db-text-primary)" }}>{address}</strong>
          </p>
        )}

        <Choice label={t("style")} values={QR_STYLES} value={opts.style} text={(v) => t(`style_${v}`)} onPick={(style) => onOpts({ ...opts, style })} />
        <Choice label={t("background")} values={QR_BACKGROUNDS} value={opts.background} text={(v) => t(`background_${v}`)} onPick={(background) => onOpts({ ...opts, background })} />
        {opts.background === "transparent" && <p role="note" style={{ ...hint, color: "var(--db-warning)" }}>{t("transparentWarning")}</p>}
        <Choice label={t("logo")} values={logoChoices} value={logoChoices.includes(opts.logo) ? opts.logo : "none"} text={(v) => t(`logo_${v}`)} onPick={(next) => onOpts({ ...opts, logo: next })} />
        {opts.logo === "venue" && logos.venueFailed && <p role="status" style={{ ...hint, color: "var(--db-warning)" }}>{t("venueLogoFailed")}</p>}

        <div role="group" aria-label={t("download")} style={row}>
          <button type="button" disabled={disabled} onClick={() => void downloadPng()} style={btn}><IconDownload size={15} /> PNG</button>
          <button type="button" disabled={disabled} onClick={() => void downloadSvg()} style={btn}><IconDownload size={15} /> SVG</button>
          <button type="button" disabled={disabled} onClick={() => void downloadCard()} style={btn}><IconDownload size={15} /> {t("pdfCard")}</button>
          <button type="button" disabled={disabled} onClick={() => void downloadLetter()} style={btn}><IconDownload size={15} /> {t("pdfLetter")}</button>
        </div>
        <div style={row}>
          <button type="button" disabled={disabled} onClick={() => void share()} style={btn}><IconShare size={15} /> {t("share")}</button>
          <button type="button" disabled={!url} onClick={() => void copyLink()} style={btn}>
            {copied ? <IconCheck size={15} /> : <IconCopy size={15} />} {copied ? t("copied") : t("copyLink")}
          </button>
          <button type="button" disabled={disabled} onClick={print} style={btn}><IconPrinter size={15} /> {t("print")}</button>
        </div>

        {error && <p role="alert" style={{ ...hint, color: "var(--db-danger)" }}>{error}</p>}
        {notice && <p role="status" style={{ ...hint, color: "var(--db-text-primary)" }}>{notice}</p>}

        <div style={{ borderTop: "1px solid var(--db-border)", paddingTop: "12px" }}>
          {confirming ? (
            <div role="group" aria-label={t("change")} style={{ display: "flex", flexDirection: "column", gap: "8px" }}>
              <p style={{ ...hint, color: "var(--db-text-primary)" }}>{target.kind === "table" ? t("confirmTable", { table: target.label }) : t("confirmRoom")}</p>
              <div style={row}>
                <button type="button" disabled={changing} onClick={() => void changeQr()} style={{ ...btn, color: "var(--db-danger)", borderColor: "var(--db-danger)" }}>
                  {changing ? t("changing") : t("confirmYes")}
                </button>
                <button type="button" disabled={changing} onClick={() => setConfirming(false)} style={btn}>{t("cancel")}</button>
              </div>
            </div>
          ) : (
            <button type="button" disabled={!url || busy} onClick={() => setConfirming(true)} style={btn}>
              <IconRefresh size={15} /> {t("change")}
            </button>
          )}
        </div>
      </div>
    </div>
  );
}

function Choice<T extends string>({ label, values, value, text, onPick }: { label: string; values: readonly T[]; value: T; text: (v: T) => string; onPick: (v: T) => void }) {
  return (
    <div role="group" aria-label={label} style={{ display: "flex", alignItems: "center", gap: "6px", flexWrap: "wrap" }}>
      <span style={{ fontSize: "12px", fontWeight: 700, color: "var(--db-text-secondary)", minWidth: "54px" }}>{label}</span>
      {values.map((v) => (
        <button
          key={v}
          type="button"
          aria-pressed={v === value}
          onClick={() => onPick(v)}
          style={{ ...btn, padding: "6px 10px", background: v === value ? "var(--db-accent)" : "transparent", color: v === value ? "var(--db-accent-text)" : "var(--db-text-primary)" }}
        >
          {text(v)}
        </button>
      ))}
    </div>
  );
}

const row: React.CSSProperties = { display: "flex", flexWrap: "wrap", gap: "8px" };
const hint: React.CSSProperties = { fontSize: "12px", color: "var(--db-text-tertiary)", margin: 0 };
const btn: React.CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  gap: "6px",
  padding: "8px 12px",
  borderRadius: "var(--db-radius)",
  border: "1px solid var(--db-border)",
  background: "transparent",
  color: "var(--db-text-primary)",
  fontSize: "13px",
  fontWeight: 600,
  cursor: "pointer",
};
