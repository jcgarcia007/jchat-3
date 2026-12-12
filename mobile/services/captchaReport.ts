/**
 * OTA-1: when the server rejects the captcha (`captcha_failed`) leave a useful trace: where the sitekey came from, whether it was there and whether
 * a token was sent. No personal data (no email, no token, no key value). Goes to Sentry (a no-op until the DSN is set, see services/monitoring.ts).
 */
import { Sentry } from './monitoring';
import { RESOLVED_SITE_KEY } from './captcha.shared';
import { captchaRejectionContext, isCaptchaRejection } from '../utils/captchaSiteKey';

export { isCaptchaRejection };

export function reportCaptchaRejection(where: string, error: unknown, tokenSent: boolean): void {
  const ctx = captchaRejectionContext({
    where,
    source: RESOLVED_SITE_KEY.source,
    enabled: RESOLVED_SITE_KEY.enabled,
    tokenSent,
    code: (error as { code?: unknown } | null)?.code,
  });
  try {
    Sentry.captureMessage('captcha_rejected', { level: 'warning', tags: { sitekey_source: ctx.sitekey_source, token_sent: String(ctx.token_sent) }, extra: ctx });
  } catch {
    // logging must never break the sign-in flow
  }
  if (__DEV__) console.warn('[captcha] rejected by the server', ctx);
}
