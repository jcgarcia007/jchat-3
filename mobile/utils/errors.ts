/**
 * JChat 3.0 — User-facing error messages.
 *
 * Never show `error.message` raw: backend/Stripe/service messages are English-only and may
 * leak internals. `toUserMessage` maps known errors to translated strings (namespace `errors`)
 * and falls back to a translated generic message. The raw error only goes to console.warn.
 *
 * Resolution order: AppError code → Supabase AuthError code → network failure →
 * PostgREST/Postgres/Stripe `code` → fallback.
 */

import { isAuthError } from '@supabase/supabase-js';
import i18n from '../i18n';
import { limitKind } from './limitErrors';

/** A known application error. `code` maps to `errors:app.<code>`; `params` are interpolated. */
export class AppError extends Error {
  readonly code: string;
  readonly params?: Record<string, unknown>;
  readonly status?: number | null;

  constructor(code: string, params?: Record<string, unknown>, status?: number | null) {
    super(code);
    this.name = 'AppError';
    this.code = code;
    this.params = params;
    this.status = status;
  }
}

/**
 * The text filter (migration 259, and the older chat filter) refuses a text with `message_not_allowed` (SQLSTATE 22023).
 * PostgREST hands it over as { code: '22023', message: 'message_not_allowed' }, a plain object (not an Error), so it is matched by message.
 */
export function isMessageNotAllowedError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false;
  const message = (err as { message?: unknown }).message;
  return typeof message === 'string' && message.includes('message_not_allowed');
}

function tr(key: string, params?: Record<string, unknown>): string | null {
  return i18n.exists(key) ? (i18n.t(key, params) as string) : null;
}

/** Own text for a server limit (too fast, file refused), or null: for screens that otherwise show their own generic message. */
export function limitMessage(err: unknown): string | null {
  const kind = limitKind(err);
  return kind ? tr(`errors:app.${kind}`) : null;
}

/** Stripe card-decline reason from the PaymentSheet, Terminal SDK or Edge Function error shapes. */
function declineMessage(err: object): string | null {
  const e = err as Record<string, unknown> & { apiError?: Record<string, unknown>; metadata?: Record<string, unknown> };
  const candidates = [
    e.declineCode,
    e.decline_code,
    e.apiError?.declineCode,
    e.metadata?.declineCode,
    e.stripeErrorCode,
    e.code,
    e.apiError?.code,
  ];
  for (const c of candidates) {
    if (typeof c === 'string') {
      const m = tr(`errors:decline.${c}`);
      if (m) return m;
    }
  }
  return null;
}

function isNetworkFailure(err: unknown): boolean {
  if (!(err instanceof Error)) return false;
  return (
    err.name === 'AuthRetryableFetchError' ||
    /network request failed|failed to fetch|network error|timed out/i.test(err.message)
  );
}

/**
 * Translated message for `err`. `fallbackKey` (a full i18n key, default `errors:generic`)
 * is used when the error is not recognised.
 */
export function toUserMessage(err: unknown, fallbackKey = 'errors:generic'): string {
  let message: string | null = limitMessage(err);
  if (message) return message;

  if (err instanceof AppError) {
    message = tr(`errors:app.${err.code}`, err.params);
  } else if (isAuthError(err)) {
    const code = typeof err.code === 'string' ? err.code : null;
    if (code) message = tr(`errors:auth.${code}`);
    // A suspended account (migration 213 sets auth.users.banned_until): code user_banned, or only the message on old servers.
    if (!message && /banned/i.test(err.message)) message = tr('errors:auth.user_banned');
    if (!message && err.status === 429) message = tr('errors:auth.over_request_rate_limit');
    if (!message && isNetworkFailure(err)) message = tr('errors:network');
  } else if (isMessageNotAllowedError(err)) {
    message = tr('errors:app.message_not_allowed');
  } else if (isNetworkFailure(err)) {
    message = tr('errors:network');
  } else if (err && typeof err === 'object') {
    // A card decline carries the issuer's reason (decline_code); show the matching message.
    const decline = declineMessage(err);
    if (decline) return decline;
    const code = (err as { code?: unknown }).code;
    if (typeof code === 'string') {
      message = tr(`errors:db.${code}`) ?? tr(`errors:stripe.${code}`) ?? tr(`errors:app.${code}`);
    }
  }

  if (!message) {
    console.warn('[errors] unmapped error:', err);
    message = (i18n.t(fallbackKey) as string) || (i18n.t('errors:generic') as string);
  }
  return message;
}
