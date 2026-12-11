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
  person: { display_name: string; name_hidden?: boolean; table_label?: string | null },
  isMe: boolean,
): GalleryCardText {
  return { name: person.name_hidden ? null : person.display_name, table: person.table_label ?? null, isMe };
}

/** Width of one card: two columns, the side margins of the panel and the gap between cards. */
export function galleryCardWidth(panelWidth: number, padding: number, gap: number): number {
  return Math.max(0, Math.floor((panelWidth - padding * 2 - gap) / 2));
}
