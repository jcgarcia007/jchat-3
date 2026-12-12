// OTA-1: after `eas update`, check what EAS really SERVES to the installed build: the manifest of the `production` channel for iOS and Android must
// carry extra.expoClient.extra.hcaptchaSiteKey (2026-12-11: an OTA went out without it). Read-only: two GET requests to u.expo.dev, nothing is changed.
// Run from mobile/:  node scripts/verify-ota-manifest.mjs   (NOT an npm script: package.json scripts are part of the EAS fingerprint)
// Exit 1 if a manifest has no sitekey (or it is the placeholder) or cannot be read.
import { fileURLToPath } from 'node:url';
import { ACTIVE_RUNTIME, RUNTIMES } from './preflight-eas.mjs';

export const PROJECT_ID = '6fd667cf-ddde-4236-83be-71b2477eaa0f';
export const CHANNEL = 'production';
const PLACEHOLDER_SITEKEY = 'PENDIENTE_SITEKEY';

/** The `manifest` part of a multipart/mixed response (or a plain JSON body). Returns the parsed manifest or null. */
export function parseManifestResponse(body, contentType = '') {
  const boundary = /boundary=("?)([^";]+)\1/i.exec(contentType)?.[2];
  if (!boundary) {
    try { return JSON.parse(body); } catch { return null; }
  }
  for (const part of body.split(`--${boundary}`)) {
    if (!/name="manifest"/i.test(part)) continue;
    const json = part.slice(part.indexOf('{'), part.lastIndexOf('}') + 1);
    try { return JSON.parse(json); } catch { return null; }
  }
  return null;
}

/** { ok, line } for one platform's manifest. */
export function checkManifest(platform, manifest) {
  if (!manifest) return { ok: false, line: `✖ ${platform}: no se pudo leer el manifiesto` };
  const key = manifest.extra?.expoClient?.extra?.hcaptchaSiteKey;
  const id = manifest.id ?? '?';
  const when = manifest.createdAt ?? '?';
  if (typeof key !== 'string' || !key.trim()) return { ok: false, line: `✖ ${platform}: update ${id} (${when}) NO lleva extra.expoClient.extra.hcaptchaSiteKey` };
  if (key.trim() === PLACEHOLDER_SITEKEY) return { ok: false, line: `✖ ${platform}: update ${id} (${when}) lleva el placeholder ${PLACEHOLDER_SITEKEY}` };
  return { ok: true, line: `✔ ${platform}: update ${id} (${when}) lleva la sitekey ${key.trim()}` };
}

export async function fetchManifest(platform, runtimeVersion, fetchImpl = fetch) {
  const res = await fetchImpl(`https://u.expo.dev/${PROJECT_ID}`, {
    headers: {
      accept: 'multipart/mixed',
      'expo-protocol-version': '1',
      'expo-platform': platform,
      'expo-runtime-version': runtimeVersion,
      'expo-channel-name': CHANNEL,
    },
  });
  if (!res.ok) return null;
  return parseManifestResponse(await res.text(), res.headers.get('content-type') ?? '');
}

async function main() {
  const runtimes = RUNTIMES[ACTIVE_RUNTIME];
  let bad = 0;
  for (const platform of ['ios', 'android']) {
    const { ok, line } = checkManifest(platform, await fetchManifest(platform, runtimes[platform]));
    console.log(line);
    if (!ok) bad++;
  }
  if (bad) {
    console.log('\n✖ El canal production sirve un manifiesto SIN sitekey. Republica con --environment production en el comando y vuelve a ejecutar esto.');
    process.exit(1);
  }
  console.log(`✔ los dos manifiestos del canal ${CHANNEL} (runtime ${ACTIVE_RUNTIME}) llevan la sitekey`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main();
