/**
 * hCaptcha sitekey resolution (OTA-1, 2026-12-11). The sitekey is PUBLIC (it ships inside every web page that shows the widget), so the app does
 * not depend on one single path to receive it: on 2026-12-11 an `eas update` published a manifest without `extra.hcaptchaSiteKey`, the app
 * thought the captcha was off, sent the login without a token and the server answered `captcha_failed`.
 *
 * Order: 1) EXPO_PUBLIC_HCAPTCHA_SITEKEY inlined by Metro  2) extra.hcaptchaSiteKey of the app config (manifest)  3) the production sitekey below.
 * The captcha is turned off ONLY in development (`__DEV__`, no key anywhere) or when a source holds the explicit placeholder: a production build
 * whose key is missing never goes quiet, it falls back to PRODUCTION_SITEKEY. Pure module (no React Native imports) so tests can load it.
 */

export const PLACEHOLDER_SITEKEY = 'PENDIENTE_SITEKEY';

/** Public production sitekey (D-38). Same value as EXPO_PUBLIC_HCAPTCHA_SITEKEY in the EAS `production` environment. Not a secret: the SECRET key lives only in Supabase. */
export const PRODUCTION_SITEKEY = '6bac235a-deba-44ea-83e0-aa343916d25c';

export type SiteKeySource = 'env' | 'config' | 'fallback' | 'dev-off' | 'placeholder-off';

export interface ResolvedSiteKey {
  /** The key to give the widget; '' when the captcha is off. */
  siteKey: string;
  source: SiteKeySource;
  /** False only for 'dev-off' and 'placeholder-off'. */
  enabled: boolean;
}

const clean = (v: unknown): string => (typeof v === 'string' ? v.trim() : '');

/** `env` = process.env.EXPO_PUBLIC_HCAPTCHA_SITEKEY, `extra` = Constants.expoConfig?.extra?.hcaptchaSiteKey, `isDev` = __DEV__. */
export function resolveSiteKey({ env, extra, isDev }: { env?: unknown; extra?: unknown; isDev: boolean }): ResolvedSiteKey {
  const fromEnv = clean(env);
  const fromExtra = clean(extra);
  if (fromEnv && fromEnv !== PLACEHOLDER_SITEKEY) return { siteKey: fromEnv, source: 'env', enabled: true };
  if (fromExtra && fromExtra !== PLACEHOLDER_SITEKEY) return { siteKey: fromExtra, source: 'config', enabled: true };
  if (fromEnv === PLACEHOLDER_SITEKEY || fromExtra === PLACEHOLDER_SITEKEY) return { siteKey: '', source: 'placeholder-off', enabled: false };
  if (isDev) return { siteKey: '', source: 'dev-off', enabled: false };
  return { siteKey: PRODUCTION_SITEKEY, source: 'fallback', enabled: true };
}

/** Supabase auth answers `captcha_failed` when it wanted a token and did not get a valid one. */
export function isCaptchaRejection(error: unknown): boolean {
  const e = error as { code?: unknown; message?: unknown } | null | undefined;
  if (!e) return false;
  if (e.code === 'captcha_failed') return true;
  return typeof e.message === 'string' && /captcha/i.test(e.message);
}

/** What goes to the error log when the server rejects the captcha: no personal data, only whether the key and the token were there. */
export function captchaRejectionContext(input: { where: string; source: SiteKeySource; enabled: boolean; tokenSent: boolean; code?: unknown }) {
  return {
    where: input.where,
    sitekey_source: input.source,
    sitekey_present: input.enabled,
    token_sent: input.tokenSent,
    code: typeof input.code === 'string' ? input.code : null,
  };
}
