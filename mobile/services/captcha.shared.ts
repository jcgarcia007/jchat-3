/**
 * JChat 3.0 — hCaptcha: pieces shared by captcha.tsx (native SDK) and captcha.web.tsx
 * (@hcaptcha/react-hcaptcha). Sitekey, kill-switch, typed errors and i18n key mapping live
 * here so both platforms expose exactly the same contract (see captcha.tsx header).
 */

import type React from 'react';
import Constants from 'expo-constants';

import { resolveSiteKey } from '../utils/captchaSiteKey';

// OTA-1: la sitekey (pública) no depende de un solo camino. Orden en utils/captchaSiteKey.ts: process.env (Metro lo incrusta; ha de escribirse
// con esta forma literal) → extra.hcaptchaSiteKey del manifiesto → constante de producción. Apagado solo en desarrollo o con el placeholder explícito.
export const RESOLVED_SITE_KEY = resolveSiteKey({
  env: process.env.EXPO_PUBLIC_HCAPTCHA_SITEKEY,
  extra: Constants.expoConfig?.extra?.hcaptchaSiteKey,
  isDev: __DEV__,
});

export const SITE_KEY: string = RESOLVED_SITE_KEY.siteKey;

/** True cuando hay una sitekey real: en producción siempre (cae a la constante si el manifiesto no la trae). */
export const isCaptchaEnabled: boolean = RESOLVED_SITE_KEY.enabled;

export type CaptchaErrorCode = 'busy' | 'network' | 'timeout' | 'unavailable' | 'expired';

export class CaptchaError extends Error {
  code: CaptchaErrorCode;
  constructor(code: CaptchaErrorCode) {
    super(code);
    this.name = 'CaptchaError';
    this.code = code;
  }
}

/**
 * Mapea un error de `getCaptchaToken()` a las claves i18n (namespace 'auth') del
 * Alert. Centralizado para que LoginScreen y RegisterStep2 no dupliquen el switch.
 */
export function captchaErrorI18nKeys(err: unknown): { titleKey: string; messageKey: string } {
  const code: CaptchaErrorCode = err instanceof CaptchaError ? err.code : 'network';
  switch (code) {
    case 'expired':
      return { titleKey: 'captcha.expiredTitle', messageKey: 'captcha.expiredMessage' };
    case 'timeout':
      return { titleKey: 'captcha.timeoutTitle', messageKey: 'captcha.timeoutMessage' };
    case 'busy':
      return { titleKey: 'captcha.busyTitle', messageKey: 'captcha.busyMessage' };
    case 'network':
    case 'unavailable':
    default:
      return { titleKey: 'captcha.errorTitle', messageKey: 'captcha.errorMessage' };
  }
}

export type UseCaptcha = {
  /** Hay sitekey real: hay que pedir token y abortar si el usuario cancela. */
  captchaEnabled: boolean;
  /**
   * Muestra el reto invisible y resuelve con el token, o `null` si el usuario
   * cancela (o si el kill-switch está activo). Rechaza con `CaptchaError` (ver
   * `.code`) en expiración, timeout, fallo de red o si el componente no está montado.
   */
  getCaptchaToken: () => Promise<string | null>;
  /** Elemento a renderizar en el árbol del consumidor (null si el captcha está off). */
  CaptchaGate: React.ReactElement | null;
};
