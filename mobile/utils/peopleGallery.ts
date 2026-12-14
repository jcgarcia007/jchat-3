/**
 * JChat 3.0 — "Personas en el local" gallery: the pure rules (no I/O, runs in Node tests).
 *   · when the panel opens and closes;
 *   · the two privacy switches (users.privacy_settings, read by the server in migration 291) and what the "así te ven" preview shows;
 *   · the line a card shows and its screen-reader label.
 * The SERVER decides who sees a name or a table; nothing here hides anything from other people.
 */

/** The most people the server returns (room_present_people). With this many the gallery says so. */
export const GALLERY_SERVER_LIMIT = 200;

export type GalleryEvent = 'toggle' | 'open' | 'close' | 'outside' | 'escape' | 'room-changed' | 'keyboard-opened' | 'left-venue';

/** Next open/closed state of the panel. Only 'toggle' and 'open' can open it, and never while the keyboard is up. */
export function nextGalleryOpen(open: boolean, event: GalleryEvent, keyboardOpen = false): boolean {
  switch (event) {
    case 'toggle':
      return keyboardOpen ? false : !open;
    case 'open':
      return !keyboardOpen;
    default:
      return false;
  }
}

/** Keys of users.privacy_settings (jsonb). A missing key means the default. */
export const GALLERY_NAME_KEY = 'showNameInVenueGallery';
export const GALLERY_TABLE_KEY = 'showTableInVenueGallery';

export interface GalleryPrefs {
  showName: boolean;
  showTable: boolean;
}

/** Name shown unless it is explicitly false; table shown only when explicitly true. Same rule as the server. */
export function galleryPrefsFrom(raw: unknown): GalleryPrefs {
  const r = raw && typeof raw === 'object' ? (raw as Record<string, unknown>) : {};
  return { showName: r[GALLERY_NAME_KEY] !== false, showTable: r[GALLERY_TABLE_KEY] === true };
}

/** What another person sees of me in the gallery, for the "así te ven" preview. Nothing is read from or sent to the server. */
export function galleryPreview(
  prefs: GalleryPrefs,
  me: { displayName: string; tableLabel?: string | null },
): { name: string | null; table: string | null } {
  const label = (me.tableLabel ?? '').trim();
  return {
    name: prefs.showName ? me.displayName.trim() || null : null,
    table: prefs.showTable && label ? label : null,
  };
}

export interface GalleryCardText {
  /** Null → the card draws no name line (the person hid it). */
  name: string | null;
  /** The table label to show after "Mesa", or null. */
  table: string | null;
  isMe: boolean;
}

export function galleryCardText(
  person: { display_name: string; name_hidden?: boolean; table_label?: string | null; handle?: string | null },
  isMe: boolean,
): GalleryCardText {
  return { name: person.name_hidden ? null : person.display_name, table: person.table_label ?? null, isMe };
}

/** Width of one card: two columns, the side margins of the panel and the gap between cards. */
export function galleryCardWidth(panelWidth: number, padding: number, gap: number): number {
  return Math.max(0, Math.floor((panelWidth - padding * 2 - gap) / 2));
}

// ── Colours: the panel wears the CHAT's theme (getChatTheme), not the system's ────────────────────────────────────────────────

/** The fields of a chat theme the panel uses (theme/chatThemes.ts ChatTheme has them all). */
export interface GalleryThemeInput {
  bg: string;
  topBg: string;
  border: string;
  accent: string;
  bubbleInBg: string;
  bubbleInText: string;
  tabInactive: string;
}

export interface GalleryColors {
  /** Panel fill over the chat. */
  panel: string;
  /** Header and footer bands. */
  band: string;
  card: string;
  cardBorder: string;
  text: string;
  textSecondary: string;
  accent: string;
  /** Photo placeholder behind the initial. */
  photoBg: string;
  /** Tint of the blur: the chat's own light / dark. */
  blurTint: 'light' | 'dark';
}

function hexParts(color: string): [number, number, number] | null {
  const m = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.exec(color);
  if (!m) return null;
  const full = m[1].length === 3 ? [...m[1]].map((x) => x + x).join('') : m[1];
  return [0, 2, 4].map((i) => parseInt(full.slice(i, i + 2), 16)) as [number, number, number];
}

/** "#rrggbb" + alpha → rgba(); any other format comes back as it is (the theme's own). */
export function galleryAlpha(color: string, alpha: number): string {
  const p = hexParts(color);
  return p ? `rgba(${p[0]},${p[1]},${p[2]},${alpha})` : color;
}

/** True when the chat background is dark (relative luminance < 0.5). */
export function galleryIsDark(bg: string): boolean {
  const p = hexParts(bg);
  if (!p) return true;
  const lin = p.map((v) => { const s = v / 255; return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4; });
  return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2] < 0.5;
}

/** Translucent over the chat (50 % panel, 85 % bands, 94 % cards) unless `solid` (Reduce transparency): everything opaque. */
export function galleryColors(theme: GalleryThemeInput, solid: boolean): GalleryColors {
  return {
    panel: solid ? theme.bg : galleryAlpha(theme.bg, 0.5),
    band: solid ? theme.topBg : galleryAlpha(theme.topBg, 0.85),
    card: solid ? theme.bubbleInBg : galleryAlpha(theme.bubbleInBg, 0.94),
    cardBorder: theme.border,
    text: theme.bubbleInText,
    textSecondary: theme.tabInactive,
    accent: theme.accent,
    photoBg: theme.bg,
    blurTint: galleryIsDark(theme.bg) ? 'dark' : 'light',
  };
}

/** Where the panel ends: just above the composer. Positions are relative to the chat container; null until both are measured. */
export function galleryBottomOffset(containerHeight: number, composerTop: number): number | null {
  if (!(containerHeight > 0) || !(composerTop > 0) || composerTop > containerHeight) return null;
  return Math.max(0, containerHeight - composerTop);
}
