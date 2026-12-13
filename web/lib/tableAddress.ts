/**
 * The readable address of a table: <venue>.jchat.cloud/<mesa>-<código>.
 *
 * The code alone identifies the table within the venue (migration 297); <mesa> is only there for people to read. It still has to fit what
 * the installed app accepts (mobile/utils/entryUrl.ts, TABLE_RE): 1–8 letters or digits. So it is derived from ANY label, and a label with
 * nothing usable (only emoji or symbols) becomes "mesa".
 */
import { venueLabel } from "./venueHost";

export function readableTableSegment(label: string): string {
  // NFKD splits accents from their letter (and fancy letters into plain ones); everything that is not a-z0-9 is then dropped.
  const plain = label.normalize("NFKD").toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 8);
  return plain || "mesa";
}

export function readableTableAddress(
  subdomain: string | null | undefined,
  slug: string | null | undefined,
  label: string,
  code: string | null | undefined,
): string | null {
  const host = venueLabel(subdomain, slug);
  return host && code ? `${host}.jchat.cloud/${readableTableSegment(label)}-${code}` : null;
}

/** What resolve_venue_entry answers, as far as this needs it. */
export type EntryDoor = (args: { p_venue: string; p_label: string; p_code: string }) => Promise<{ table_qr_token?: string | null }[] | null>;

/**
 * The address, only if the door really opens THIS table with it. That keeps it hidden on a server that does not have migration 297 yet
 * (there only some names resolve), so the web and the migration can be published in either order.
 */
export async function confirmedTableAddress(
  door: EntryDoor,
  subdomain: string | null | undefined,
  slug: string | null | undefined,
  label: string,
  code: string | null | undefined,
  tableQrToken: string,
): Promise<string | null> {
  const address = readableTableAddress(subdomain, slug, label, code);
  const venue = venueLabel(subdomain, slug);
  if (!address || !venue || !code) return null;
  try {
    const rows = await door({ p_venue: venue, p_label: readableTableSegment(label), p_code: code });
    return rows?.[0]?.table_qr_token === tableQrToken ? address : null;
  } catch {
    return null;
  }
}
