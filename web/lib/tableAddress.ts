/**
 * The readable address of a table: <venue>.jchat.cloud/<mesa>-<código>.
 *
 * Shown only when it really works. The chat web app accepts <mesa> as 1–8 letters or digits (mobile/utils/entryUrl.ts, TABLE_RE) and
 * resolve_venue_entry finds the table only when its label is exactly <mesa>, "t<mesa>" or "mesa <mesa>" (no case, no other prefix).
 * A label like "Table 1" matches neither, so it gets no address.
 */
import { venueLabel } from "./venueHost";

export function readableTableSegment(label: string): string | null {
  const l = label.toLowerCase();
  const prefixed = /^(?:mesa ([a-z0-9]{1,8})|t(\d{1,7}))$/.exec(l);
  if (prefixed) return prefixed[1] ?? prefixed[2];
  return /^[a-z0-9]{1,8}$/.test(l) ? l : null;
}

export function readableTableAddress(
  subdomain: string | null | undefined,
  slug: string | null | undefined,
  label: string,
  code: string | null | undefined,
): string | null {
  const host = venueLabel(subdomain, slug);
  const segment = readableTableSegment(label);
  return host && segment && code ? `${host}.jchat.cloud/${segment}-${code}` : null;
}
