/**
 * JChat 3.0 — QR drawing (pure: no DOM, runs in Node tests).
 *
 * ONE geometry gives the SVG, the canvas PNG and, through the PNG, the PDFs: what is previewed is what is downloaded.
 * Colours are literal black and white on purpose (a QR is not themed). Error correction is always "H" so the centre logo,
 * at most QR_LOGO_RATIO of the width, stays inside the recoverable area. scripts/qr-render.test.mjs reads every combination back.
 */
import QRCode from "qrcode";

export const QR_STYLES = ["square", "dots", "rounded"] as const;
export const QR_BACKGROUNDS = ["white", "transparent"] as const;
export const QR_LOGOS = ["none", "jchat", "venue"] as const;

export type QrStyle = (typeof QR_STYLES)[number];
export type QrBackground = (typeof QR_BACKGROUNDS)[number];
export type QrLogoChoice = (typeof QR_LOGOS)[number];

export interface QrOptions {
  style: QrStyle;
  background: QrBackground;
  logo: QrLogoChoice;
}

export const DEFAULT_QR_OPTIONS: QrOptions = { style: "square", background: "white", logo: "jchat" };

/** Modules of empty margin around the symbol (the QR specification asks for 4). */
export const QR_QUIET_ZONE = 4;
/** Side of the centre logo box (its white pad included) relative to the whole image width. */
export const QR_LOGO_RATIO = 0.22;
/** Pad between the box and the logo image, relative to the box. */
export const QR_LOGO_PAD = 0.08;

export interface QrGeometry {
  /** Width and height in modules, quiet zone included. */
  size: number;
  /** SVG path data (also valid for canvas Path2D) of everything that is painted black. */
  path: string;
  /** White square for the logo, in module units; null without logo. */
  logoBox: { x: number; y: number; side: number } | null;
}

export function qrGeometry(url: string, style: QrStyle, withLogo: boolean): QrGeometry {
  const matrix = QRCode.create(url, { errorCorrectionLevel: "H" }).modules;
  const n = matrix.size;
  const size = n + QR_QUIET_ZONE * 2;
  const side = size * QR_LOGO_RATIO;
  const logoBox = withLogo ? { x: (size - side) / 2, y: (size - side) / 2, side } : null;

  const dark = (row: number, col: number) => row >= 0 && col >= 0 && row < n && col < n && matrix.get(row, col) === 1;
  // The three finder patterns stay solid squares in every style: they are what a camera locks on to.
  const inFinder = (row: number, col: number) => (row < 7 && (col < 7 || col >= n - 7)) || (row >= n - 7 && col < 7);
  const underLogo = (x: number, y: number) =>
    !!logoBox && x + 1 > logoBox.x && x < logoBox.x + logoBox.side && y + 1 > logoBox.y && y < logoBox.y + logoBox.side;

  const parts: string[] = [];
  for (let row = 0; row < n; row++) {
    for (let col = 0; col < n; col++) {
      if (!dark(row, col)) continue;
      const x = col + QR_QUIET_ZONE;
      const y = row + QR_QUIET_ZONE;
      if (underLogo(x, y)) continue;
      if (style === "square" || inFinder(row, col)) {
        parts.push(`M${x} ${y}h1v1h-1z`);
      } else if (style === "dots") {
        parts.push(`M${x + 0.04} ${y + 0.5}a0.46 0.46 0 1 0 0.92 0a0.46 0.46 0 1 0 -0.92 0z`);
      } else {
        // rounded: a corner is rounded only when both neighbours that touch it are light
        const up = dark(row - 1, col);
        const down = dark(row + 1, col);
        const left = dark(row, col - 1);
        const right = dark(row, col + 1);
        const tl = !up && !left ? 0.5 : 0;
        const tr = !up && !right ? 0.5 : 0;
        const br = !down && !right ? 0.5 : 0;
        const bl = !down && !left ? 0.5 : 0;
        const arc = (r: number, ex: number, ey: number) => (r ? `A${r} ${r} 0 0 1 ${ex} ${ey}` : "");
        parts.push(
          `M${x + tl} ${y}H${x + 1 - tr}${arc(tr, x + 1, y + tr)}V${y + 1 - br}${arc(br, x + 1 - br, y + 1)}` +
            `H${x + bl}${arc(bl, x, y + 1 - bl)}V${y + tl}${arc(tl, x + tl, y)}z`,
        );
      }
    }
  }
  return { size, path: parts.join(""), logoBox };
}

export function qrSvg(url: string, opts: Pick<QrOptions, "style" | "background">, logoDataUrl: string | null, pixels = 1024): string {
  const { size, path, logoBox } = qrGeometry(url, opts.style, !!logoDataUrl);
  const bg = opts.background === "white" ? `<rect width="${size}" height="${size}" fill="#ffffff"/>` : "";
  let logo = "";
  if (logoBox && logoDataUrl) {
    const pad = logoBox.side * QR_LOGO_PAD;
    const inner = logoBox.side - pad * 2;
    logo =
      `<rect x="${logoBox.x}" y="${logoBox.y}" width="${logoBox.side}" height="${logoBox.side}" rx="${pad * 2}" fill="#ffffff"/>` +
      `<image href="${logoDataUrl}" x="${logoBox.x + pad}" y="${logoBox.y + pad}" width="${inner}" height="${inner}" preserveAspectRatio="xMidYMid meet"/>`;
  }
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" width="${pixels}" height="${pixels}" viewBox="0 0 ${size} ${size}">` +
    `${bg}<path fill="#000000" d="${path}"/>${logo}</svg>`
  );
}

// ─── File names ───────────────────────────────────────────────────────────────

const clean = (s: string) =>
  s
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 59)
    .replace(/-+$/, "");

/** `{venue}-{table}`: letters, numbers and hyphens only. */
export function qrFileName(venue: string, name: string): string {
  return [clean(venue), clean(name)].filter(Boolean).join("-") || "qr";
}

export function uniqueFileNames(names: string[]): string[] {
  const used = new Set<string>();
  return names.map((name) => {
    let candidate = name;
    for (let i = 2; used.has(candidate); i++) candidate = `${name}-${i}`;
    used.add(candidate);
    return candidate;
  });
}

// ─── Preferences per venue ────────────────────────────────────────────────────

type Storageish = Pick<Storage, "getItem" | "setItem"> | null;
const key = (businessId: string) => `jchat.qr.${businessId}`;
const oneOf = <T extends string>(list: readonly T[], value: unknown, fallback: T): T =>
  (list as readonly unknown[]).includes(value) ? (value as T) : fallback;

export function loadQrPrefs(storage: Storageish, businessId: string): QrOptions {
  try {
    const raw = JSON.parse(storage?.getItem(key(businessId)) ?? "null") as Partial<QrOptions> | null;
    return {
      style: oneOf(QR_STYLES, raw?.style, DEFAULT_QR_OPTIONS.style),
      background: oneOf(QR_BACKGROUNDS, raw?.background, DEFAULT_QR_OPTIONS.background),
      logo: oneOf(QR_LOGOS, raw?.logo, DEFAULT_QR_OPTIONS.logo),
    };
  } catch {
    return DEFAULT_QR_OPTIONS;
  }
}

export function saveQrPrefs(storage: Storageish, businessId: string, opts: QrOptions): void {
  try {
    storage?.setItem(key(businessId), JSON.stringify(opts));
  } catch {
    // private mode / blocked storage: the choice just is not remembered
  }
}
