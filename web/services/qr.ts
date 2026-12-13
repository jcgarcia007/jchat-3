/**
 * JChat 3.0 — QR Code Service (browser side).
 *
 * The drawing is in @/lib/qrRender (one geometry for every format). Here: the printed links, and PNG / PDF / ZIP files made from it.
 * jspdf and fflate are loaded only when a PDF or a ZIP is asked for.
 */

import QRCode from "qrcode";
import { QR_LOGO_PAD, qrGeometry, type QrOptions } from "@/lib/qrRender";

// ─── URL helper ───────────────────────────────────────────────────────────────

/**
 * Host baked into every printed QR. FIXED to the production domain: never
 * window.location.origin (a QR generated from a preview/other domain would be
 * printed with that domain) and never vercel.app (universal links and the
 * single entry door need one verified domain).
 */
export const QR_HOST = "https://jchat.cloud";

/** The printed link of a chat room: /c/{rooms.qr_token}. */
export function roomQrUrl(qrToken: string): string {
  return `${QR_HOST}/c/${qrToken}`;
}

/** The printed link of a table: /t/{tables.qr_token}. The same in Mesas and in Salas. */
export function tableQrUrl(qrToken: string): string {
  return `${QR_HOST}/t/${qrToken}`;
}

/** Plain square QR as SVG text, without logo (public download page). */
export async function generateQrSvg(url: string): Promise<string> {
  return QRCode.toString(url, { type: "svg", errorCorrectionLevel: "H", margin: 2, color: { dark: "#000000", light: "#ffffff" } });
}

// ─── Images ───────────────────────────────────────────────────────────────────

function loadImage(src: string): Promise<HTMLImageElement> {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error("image failed to load"));
    img.src = src;
  });
}

/** An image (own asset or the venue's) as a data URL, so SVG/PNG/PDF can embed it. null when it cannot be read. */
export async function loadImageDataUrl(src: string): Promise<string | null> {
  try {
    const res = await fetch(src);
    if (!res.ok) return null;
    const blob = await res.blob();
    if (!blob.type.startsWith("image/")) return null;
    const dataUrl = await new Promise<string>((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result as string);
      reader.onerror = () => reject(reader.error);
      reader.readAsDataURL(blob);
    });
    await loadImage(dataUrl);
    return dataUrl;
  } catch {
    return null;
  }
}

/** PNG (data URL) of the QR exactly as previewed. */
export async function qrPngDataUrl(url: string, opts: QrOptions, logo: string | null, pixels = 1024): Promise<string> {
  const { size, path, logoBox } = qrGeometry(url, opts.style, !!logo);
  const canvas = document.createElement("canvas");
  canvas.width = pixels;
  canvas.height = pixels;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("canvas unavailable");
  ctx.scale(pixels / size, pixels / size);
  if (opts.background === "white") {
    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, size, size);
  }
  ctx.fillStyle = "#000000";
  ctx.fill(new Path2D(path));
  if (logo && logoBox) {
    const img = await loadImage(logo);
    const pad = logoBox.side * QR_LOGO_PAD;
    const inner = logoBox.side - pad * 2;
    ctx.fillStyle = "#ffffff";
    ctx.beginPath();
    ctx.roundRect(logoBox.x, logoBox.y, logoBox.side, logoBox.side, pad * 2);
    ctx.fill();
    const w = img.naturalWidth || 1;
    const h = img.naturalHeight || 1;
    const k = Math.min(inner / w, inner / h);
    ctx.drawImage(img, logoBox.x + (logoBox.side - w * k) / 2, logoBox.y + (logoBox.side - h * k) / 2, w * k, h * k);
  }
  return canvas.toDataURL("image/png");
}

export function saveBlob(blob: Blob, filename: string): void {
  const href = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = href;
  a.download = filename;
  a.style.display = "none";
  document.body.appendChild(a);
  a.click();
  setTimeout(() => {
    a.remove();
    URL.revokeObjectURL(href);
  }, 1000);
}

export async function dataUrlToBlob(dataUrl: string): Promise<Blob> {
  // no fetch(data:) — connect-src of the panel's CSP does not allow it
  const [head, body] = dataUrl.split(",");
  const bytes = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return new Blob([bytes], { type: head.slice(5, head.indexOf(";")) });
}

// ─── PDF and ZIP ──────────────────────────────────────────────────────────────

export interface QrPrintItem {
  url: string;
  venue: string;
  /** Table or room name. */
  name: string;
  /** File name without extension (ZIP). */
  fileName: string;
  /** Readable address, printed on the Letter page only. */
  address?: string | null;
}

export interface QrPrintTexts {
  /** "Scan to join the chat", in the panel's language. */
  cta: string;
}

type Doc = import("jspdf").jsPDF;

// PDFs are always printed on white, whatever background was chosen for PNG/SVG.
const pdfPng = (url: string, opts: QrOptions, logo: string | null) => qrPngDataUrl(url, { ...opts, background: "white" }, logo);

/** One table card of w×h mm with its top-left corner at (x, y): venue, table, QR, call to action. */
function drawCard(doc: Doc, x: number, y: number, w: number, h: number, item: QrPrintItem, png: string, texts: QrPrintTexts): void {
  const cx = x + w / 2;
  const line = (text: string, width: number) => (doc.splitTextToSize(text, width) as string[])[0];
  doc.setFont("helvetica", "normal");
  doc.setFontSize(11);
  doc.text(line(item.venue, w - 8), cx, y + 8, { align: "center" });
  doc.setFont("helvetica", "bold");
  doc.setFontSize(18);
  doc.text(line(item.name, w - 8), cx, y + 16, { align: "center" });
  const side = Math.min(w - 16, h - 30);
  doc.addImage(png, "PNG", cx - side / 2, y + 19, side, side, undefined, "FAST");
  doc.setFont("helvetica", "normal");
  doc.setFontSize(10);
  doc.text(line(texts.cta, w - 6), cx, y + 19 + side + 6, { align: "center" });
}

/** Small card to print and leave on the table (A6). */
export async function qrCardPdf(item: QrPrintItem, opts: QrOptions, logo: string | null, texts: QrPrintTexts): Promise<Blob> {
  const { jsPDF } = await import("jspdf");
  const doc = new jsPDF({ unit: "mm", format: "a6" });
  drawCard(doc, 0, 4, 105, 130, item, await pdfPng(item.url, opts, logo), texts);
  return doc.output("blob");
}

/** One Letter page with a large centred QR. */
export async function qrLetterPdf(item: QrPrintItem, opts: QrOptions, logo: string | null, texts: QrPrintTexts): Promise<Blob> {
  const { jsPDF } = await import("jspdf");
  const doc = new jsPDF({ unit: "mm", format: "letter" });
  const cx = 215.9 / 2;
  doc.setFont("helvetica", "bold");
  doc.setFontSize(24);
  doc.text(item.venue, cx, 32, { align: "center", maxWidth: 190 });
  doc.setFont("helvetica", "normal");
  doc.setFontSize(18);
  doc.text(item.name, cx, 48, { align: "center", maxWidth: 190 });
  doc.addImage(await pdfPng(item.url, opts, logo), "PNG", cx - 80, 60, 160, 160, undefined, "FAST");
  doc.setFont("helvetica", "bold");
  doc.setFontSize(18);
  doc.text(texts.cta, cx, 236, { align: "center" });
  doc.setFont("helvetica", "normal");
  doc.setFontSize(10);
  doc.text(item.address ?? item.url, cx, 248, { align: "center", maxWidth: 190 });
  return doc.output("blob");
}

/** Several table cards per Letter page (2 × 3), with dashed cut guides. Opens the print dialog when the viewer allows it. */
export async function qrSheetPdf(items: QrPrintItem[], opts: QrOptions, logo: string | null, texts: QrPrintTexts): Promise<Blob> {
  const { jsPDF } = await import("jspdf");
  const doc = new jsPDF({ unit: "mm", format: "letter" });
  const W = 95;
  const H = 88;
  const left = (215.9 - W * 2) / 2;
  const top = (279.4 - H * 3) / 2;
  for (let i = 0; i < items.length; i++) {
    if (i > 0 && i % 6 === 0) doc.addPage("letter");
    const x = left + (i % 2) * W;
    const y = top + Math.floor((i % 6) / 2) * H;
    drawCard(doc, x, y, W, H, items[i], await pdfPng(items[i].url, opts, logo), texts);
    doc.setDrawColor(150);
    doc.setLineDashPattern([2, 2], 0);
    doc.rect(x, y, W, H);
  }
  doc.autoPrint();
  return doc.output("blob");
}

/** One PNG per item, with the chosen style, background and logo. */
export async function qrZip(items: QrPrintItem[], opts: QrOptions, logo: string | null): Promise<Blob> {
  const { zipSync } = await import("fflate");
  const files: Record<string, Uint8Array> = {};
  for (const item of items) {
    const blob = await dataUrlToBlob(await qrPngDataUrl(item.url, opts, logo));
    files[`${item.fileName}.png`] = new Uint8Array(await blob.arrayBuffer());
  }
  // PNGs are already compressed
  return new Blob([zipSync(files, { level: 0 }) as BlobPart], { type: "application/zip" });
}
