/**
 * JChat 3.0 — which dm_messages.media_url values the app will load (Lote H, MOB-2). Pure: no I/O, runs in Node tests.
 *
 * A DM photo lives in the PRIVATE `dm-media` bucket of THIS project and is stored as a PATH `{conversation_id}/{sender_uid}/{file}`.
 * The column is written by the other person's client, so it can hold anything: an `https://other-host/pixel.png` would make every
 * viewer's device call that host (IP leak, tracking) and pass a photo the moderation never saw. Only two shapes are accepted:
 *   - the stored path above (for THIS conversation, and the author's own folder when the sender is known);
 *   - a URL of this project's Storage for that same `dm-media` object (older rows / signed URLs).
 * Anything else (another host, http, userinfo tricks, `..`, file:// from a peer) is not rendered.
 */

const UUID = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';
const FILE = '[A-Za-z0-9][A-Za-z0-9._-]{0,127}';

export interface DmMediaScope {
  /** The conversation the message belongs to: the path must be inside its folder. */
  conversationId?: string | null;
  /** The message's author: the path must be inside THEIR folder (Storage policy: {conversation}/{uid}/…). */
  senderId?: string | null;
}

function pathMatches(path: string, scope: DmMediaScope): boolean {
  const m = new RegExp(`^(${UUID})/(${UUID})/(${FILE})$`, 'i').exec(path);
  if (!m || m[3].includes('..')) return false;
  if (scope.conversationId && m[1].toLowerCase() !== scope.conversationId.toLowerCase()) return false;
  if (scope.senderId && m[2].toLowerCase() !== scope.senderId.toLowerCase()) return false;
  return true;
}

function split(url: string): { authority: string; path: string } | null {
  const match = /^https:\/\/([^/?#]+)(\/[^?#]*)?/i.exec(url.trim());
  return match ? { authority: match[1].toLowerCase(), path: match[2] ?? '' } : null;
}

/** Is this media_url a photo of this project's `dm-media` bucket (stored path, or a URL of this project's Storage)? */
export function isDmMediaRef(value: string | null | undefined, projectUrl: string, scope: DmMediaScope = {}): boolean {
  if (!value || typeof value !== 'string') return false;
  if (!/^[A-Za-z][A-Za-z0-9+.-]*:/.test(value)) return pathMatches(value, scope);
  const target = split(value);
  const base = split(projectUrl);
  if (!target || !base || target.authority !== base.authority) return false;
  const m = /^\/storage\/v1\/object\/(?:public|sign|authenticated)\/dm-media\/(.+)$/.exec(target.path);
  if (!m) return false;
  let rest = m[1];
  try {
    rest = decodeURIComponent(rest);
  } catch {
    return false;
  }
  return pathMatches(rest, scope);
}
