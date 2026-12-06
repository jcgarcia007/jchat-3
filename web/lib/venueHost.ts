/**
 * JChat 3.0 — the public host of a venue's chat: https://<label>.jchat.cloud, where <label> is `subdomain || slug`.
 *
 * The label comes from the database (businesses.slug / subdomain), so it is validated before it is put in front of ".jchat.cloud": a value like
 * `evil.com#` would turn `https://evil.com#.jchat.cloud/...` into a link or redirect to another site (P04-06). Only one DNS label is accepted:
 * lowercase letters, digits and inner hyphens, 1–63 characters. Anything else returns null and the caller shows no link to that host.
 * The same rule is the CHECK on businesses.slug (migration 283).
 */

export const VENUE_LABEL_PATTERN = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;

export const VENUE_HOST_SUFFIX = ".jchat.cloud";

/** The label to use for a venue (`subdomain` wins over `slug`), or null when it is not a valid single DNS label. */
export function venueLabel(subdomain: string | null | undefined, slug: string | null | undefined): string | null {
  const label = subdomain || slug;
  return typeof label === "string" && VENUE_LABEL_PATTERN.test(label) ? label : null;
}

/** `https://<label>.jchat.cloud`, or null when the label is not valid. No trailing slash. */
export function venueHostUrl(subdomain: string | null | undefined, slug: string | null | undefined): string | null {
  const label = venueLabel(subdomain, slug);
  return label ? `https://${label}${VENUE_HOST_SUFFIX}` : null;
}
