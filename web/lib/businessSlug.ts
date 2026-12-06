/**
 * JChat 3.0 — the slug a new business gets at registration (businesses.slug, also the host https://<slug>.jchat.cloud).
 *
 * It must always satisfy the database rule (migration 283: ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$, see lib/venueHost.ts), whatever the name is:
 *   · accents are folded (Café → cafe), anything that is not a-z / 0-9 becomes one hyphen, hyphens at the ends are dropped;
 *   · the name part is cut at 40 characters, so name + "-" + 4-character suffix is at most 45 (the old limit of 60 + 5 overflowed 63);
 *   · a name with nothing usable (emoji, other alphabets, punctuation only) falls back to "negocio" instead of producing "-ab12".
 * The suffix keeps the slug unique (businesses_slug_key); it also guarantees the result is never a bare reserved name like "www".
 */

import { VENUE_LABEL_PATTERN } from "@/lib/venueHost";

const MAX_NAME_PART = 40;
const FALLBACK = "negocio";

/** The readable part of the slug (no suffix). Never empty, never starts or ends with a hyphen. */
export function businessSlugBase(name: string): string {
  const base = name
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, MAX_NAME_PART)
    .replace(/-+$/g, "");
  return base || FALLBACK;
}

/** Four lowercase letters/digits. */
export function newSlugSuffix(random: () => number = Math.random): string {
  return (random().toString(36) + "0000").replace(/[^a-z0-9]/g, "").padEnd(4, "0").slice(0, 4);
}

/** The slug for a new business: `<base>-<suffix>`. Always a valid host label. */
export function businessSlug(name: string, suffix: string = newSlugSuffix()): string {
  const clean = suffix.toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 4).padEnd(4, "0");
  const slug = `${businessSlugBase(name)}-${clean}`;
  return VENUE_LABEL_PATTERN.test(slug) ? slug : `${FALLBACK}-${clean}`;
}
