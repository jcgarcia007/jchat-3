/**
 * JChat 3.0 — Sentry configuration and privacy rules (pure: no Sentry import, no React; runs in Node tests).
 *
 * Privacy by default: no PII (`sendDefaultPii: false`), only the user's ID is ever attached, console breadcrumbs are
 * dropped, and `scrubEvent` removes e-mail / IP / location and any field that may carry a coordinate, a token or a
 * password, wherever it sits in the event. Without a DSN nothing is initialised (`buildSentryOptions` → null).
 */

/** Field names that never leave the device (compared in lower case, at any depth). */
export const SENSITIVE_KEYS: ReadonlySet<string> = new Set([
  'lat',
  'lng',
  'latitude',
  'longitude',
  'token',
  'table_qr_token',
  'password',
  // closely related names, same risk
  'access_token',
  'refresh_token',
  'authorization',
  'tracking_code',
  'trackingcode',
  'receipt_code',
  'receiptcode',
  // query string / fragment that the HTTP integrations record next to the URL
  'http.query',
  'http.fragment',
]);

const MAX_DEPTH = 12;

/** A Supabase URL (our project host, or any /rest|auth|storage|functions|realtime/v1/ path): its query carries filters, ids, names, e-mails. */
const SUPABASE_QUERY = /((?:[a-z]+:\/\/[^\s?#"']*\.supabase\.(?:co|in)|\/(?:rest|auth|storage|functions|realtime)\/v1(?=\/))[^\s?#"']*)[?#][^\s"']*/gi;
/** /c/<token>, /t/<token>, /r/<receipt code> (also jchat://c/<token>). */
const ROUTE_TOKEN = /((?:\/|jchat:\/\/)(?:c|t|r)\/)(?!<redacted>)[^\s\/?#"']+/gi;
/** The printed table code of a venue: jchat://v/<venue>/<table>-<code> and https://<venue>.jchat.cloud/<table>-<code>. */
const TABLE_CODE = /((?:jchat:\/\/v\/[^\s\/?#"']+|\.jchat\.cloud)\/)\d{1,4}-[a-z0-9]{3,12}\b/gi;

/** Removes Supabase query strings and replaces route tokens with <redacted> in any text. */
export function redactUrls(text: string): string {
  return text.replace(SUPABASE_QUERY, '$1').replace(ROUTE_TOKEN, '$1<redacted>').replace(TABLE_CODE, '$1<redacted>');
}

function scrubValue(value: unknown, depth: number, seen: WeakMap<object, unknown>): unknown {
  if (typeof value === 'string') return redactUrls(value);
  if (value === null || typeof value !== 'object' || depth > MAX_DEPTH) return value;
  if (seen.has(value as object)) return seen.get(value as object); // the scrubbed copy, never the original
  if (Array.isArray(value)) {
    const list: unknown[] = [];
    seen.set(value, list);
    for (const item of value) list.push(scrubValue(item, depth + 1, seen));
    return list;
  }
  const out: Record<string, unknown> = {};
  seen.set(value as object, out);
  for (const [key, inner] of Object.entries(value as Record<string, unknown>)) {
    if (SENSITIVE_KEYS.has(key.toLowerCase())) continue;
    out[key] = scrubValue(inner, depth + 1, seen);
  }
  return out;
}

/** `beforeSend`: returns a copy of the event without e-mail, IP, location and sensitive fields (everything else is kept). */
export function scrubEvent<T>(event: T): T {
  if (event === null || typeof event !== 'object') return event;
  const copy = scrubValue(event, 0, new WeakMap()) as Record<string, any>;
  if (copy.user && typeof copy.user === 'object') {
    delete copy.user.email;
    delete copy.user.ip_address;
  }
  if (copy.contexts && typeof copy.contexts === 'object') delete copy.contexts.location;
  return copy as T;
}

/** `beforeBreadcrumb`: drops console breadcrumbs (they may print anything) and scrubs the data of the rest. */
export function scrubBreadcrumb<T extends { category?: string; data?: unknown }>(breadcrumb: T): T | null {
  if (breadcrumb.category === 'console') return null;
  return scrubValue(breadcrumb, 0, new WeakMap()) as T;
}

/** The DSN, or null when it is missing / blank / a placeholder (then Sentry is NOT initialised). */
export function resolveDsn(raw: string | null | undefined): string | null {
  const dsn = (raw ?? '').trim();
  if (!dsn || /^(PENDIENTE|TODO|CHANGEME|your[-_ ]?dsn)/i.test(dsn)) return null;
  return /^https?:\/\//i.test(dsn) ? dsn : null;
}

export interface MonitoringOptions {
  dsn: string;
  sendDefaultPii: false;
  tracesSampleRate: number;
  replaysSessionSampleRate: number;
  replaysOnErrorSampleRate: number;
  beforeSend: typeof scrubEvent;
  beforeSendTransaction: typeof scrubEvent;
  beforeBreadcrumb: typeof scrubBreadcrumb;
}

/** The options for Sentry.init, or null (no DSN → no initialisation). Integrations (replay) are added by the caller. */
export function buildSentryOptions(rawDsn: string | null | undefined): MonitoringOptions | null {
  const dsn = resolveDsn(rawDsn);
  if (!dsn) return null;
  return {
    dsn,
    sendDefaultPii: false,
    tracesSampleRate: 0.2,
    replaysSessionSampleRate: 0,
    replaysOnErrorSampleRate: 1.0,
    beforeSend: scrubEvent,
    beforeSendTransaction: scrubEvent, // performance events carry the HTTP spans
    beforeBreadcrumb: scrubBreadcrumb,
  };
}
