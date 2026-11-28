/**
 * JChat 3.0 — Safe redirect-path guard (W2, auditoría 2026-07-09; WEB-1 Lote H).
 *
 * Previene open-redirect: un `?next=` / `?redirect=` controlado por el usuario solo
 * debe poder apuntar a una ruta INTERNA. `startsWith('/')` NO basta: `//evil.com`
 * (protocol-relative), `/\evil.com` (algunos navegadores tratan `\` como `/`) y
 * `/\t/evil.com` (el navegador elimina tab/LF/CR al parsear la URL, y queda `//evil.com`).
 *
 * Reglas (tras decodificar %XX, hasta 3 pasadas por si viene doblemente codificado):
 *  - empieza con `/`;
 *  - sin caracteres de control (U+0000–U+001F, U+007F–U+009F) ni espacios (incluye \t \n \r);
 *  - sin barra invertida;
 *  - no empieza con `//`;
 *  - al resolverla con `new URL(path, origen)` el origen no cambia.
 * La raíz `/` sola es válida. Un `%` mal formado se rechaza.
 */
const SENTINEL_ORIGIN = "https://jchat-redirect-check.invalid";
/** true si el carácter es de control, espacio (ASCII o Unicode), invisible o barra invertida. */
function hasForbiddenChar(value: string): boolean {
  for (const ch of value) {
    const c = ch.codePointAt(0)!;
    if (c <= 0x20 || (c >= 0x7f && c <= 0xa0) || c === 0x5c) return true;
    if (c === 0x1680 || (c >= 0x2000 && c <= 0x200f) || c === 0x2028 || c === 0x2029) return true;
    if (c === 0x202f || c === 0x205f || c === 0x3000 || c === 0xfeff) return true;
  }
  return false;
}

export function isSafeRedirectPath(path: string | null | undefined): path is string {
  if (typeof path !== "string" || path[0] !== "/") return false;

  let normalized = path;
  for (let i = 0; i < 3; i++) {
    if (!normalized.includes("%")) break;
    try {
      normalized = decodeURIComponent(normalized);
    } catch {
      return false;
    }
  }
  if (normalized.includes("%") && /%[0-9a-fA-F]{2}/.test(normalized)) return false; // más de 3 niveles

  if (hasForbiddenChar(path) || hasForbiddenChar(normalized)) return false;
  if (normalized[0] !== "/" || normalized.startsWith("//")) return false;

  try {
    if (new URL(path, SENTINEL_ORIGIN).origin !== SENTINEL_ORIGIN) return false;
    if (new URL(normalized, SENTINEL_ORIGIN).origin !== SENTINEL_ORIGIN) return false;
  } catch {
    return false;
  }
  return true;
}
