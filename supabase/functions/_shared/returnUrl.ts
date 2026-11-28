/**
 * JChat 3.0 — allowed redirect targets for Stripe Checkout / Billing Portal (Lote H, EDGE-3).
 *
 * `success_url`, `cancel_url` and `return_url` come from the client. Stripe sends the user's browser there, so an
 * arbitrary value is an open redirect on a payment page. Only these origins are accepted:
 *   - https://jchat.cloud (exact origin: no subdomain, no other port, no credentials)
 *   - http://localhost / http://127.0.0.1 (any port) for local development
 * Anything else (other host, http on a real host, javascript:, userinfo tricks, non-strings) falls back to the default.
 */

export const ALLOWED_PROD_ORIGIN = "https://jchat.cloud";
const DEV_HOSTS = new Set(["localhost", "127.0.0.1"]);

export function isAllowedReturnUrl(value: unknown): value is string {
  if (typeof value !== "string" || value.length === 0 || value.length > 2048) return false;
  // Control characters / whitespace / backslashes make parsers disagree: refuse them outright.
  if (/[\s\u0000-\u001f\u007f\\]/.test(value)) return false;
  let u: URL;
  try {
    u = new URL(value);
  } catch {
    return false;
  }
  if (u.username || u.password) return false;
  if (u.origin === ALLOWED_PROD_ORIGIN) return true;
  return u.protocol === "http:" && DEV_HOSTS.has(u.hostname);
}

/** The client's URL when its origin is allowed, otherwise the server default. */
export function safeReturnUrl(value: unknown, fallback: string): string {
  return isAllowedReturnUrl(value) ? value : fallback;
}
