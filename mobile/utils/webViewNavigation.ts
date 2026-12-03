/**
 * What the menu WebView does with a navigation (MOB-17). Pure.
 *
 *   load     — stays inside the WebView: https on our own domain (and https/about sub-frames such as Stripe.js)
 *   external — handed to the system with Linking: https elsewhere, tel:, mailto:, maps:, geo:
 *   block    — everything else (http:, javascript:, data:, file:, intent:, other apps' schemes…)
 *
 * `http:` is not needed: our menu is https, so it is blocked too.
 */

export type WebViewNavigation = 'load' | 'external' | 'block';

const OWN_DOMAIN = /^https:\/\/([a-z0-9-]+\.)*jchat\.cloud(\/|$|\?|#)/i;
const EXTERNAL_SCHEMES = ['https', 'tel', 'mailto', 'maps', 'geo'];

export function webViewNavigation(url: string, isTopFrame?: boolean): WebViewNavigation {
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(url)?.[1]?.toLowerCase();
  if (!scheme) return 'block';
  if (url === 'about:blank' || OWN_DOMAIN.test(url)) return 'load';
  // isTopFrame is only reported by iOS; when it is missing the request is treated as a page navigation.
  if (isTopFrame === false) return scheme === 'https' || scheme === 'about' ? 'load' : 'block';
  return EXTERNAL_SCHEMES.includes(scheme) ? 'external' : 'block';
}
