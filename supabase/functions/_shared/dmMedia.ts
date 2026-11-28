/**
 * JChat 3.0 — which dm_messages.media_url values the moderation function may look at (Lote H, MOB-2 / A6).
 *
 * The app stores in dm_messages.media_url the PATH of the photo inside the PRIVATE `dm-media` bucket:
 *   {conversation_id}/{sender_uid}/{timestamp}_{rand}.{ext}
 * Anything else (an http(s) / file / content / data URL, a path with `..`, a different shape) is NOT an object of that
 * bucket: it can point to any external host, so it must never be marked `clear` (before Lote H every value with a
 * URL scheme was marked `clear` without being looked at). Such a value is `reject`ed: hidden from the receiver and
 * escalated through the existing 'rejected' verdict (the dm_messages CHECK only allows pending/clear/blurred/rejected;
 * `blurred` would still let the receiver tap "View anyway" and load the external URL).
 */

export const DM_MEDIA_BUCKET = "dm-media";

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const DM_PHOTO_PATH_RE = new RegExp(`^${UUID}/${UUID}/[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`, "i");

export type DmMediaClass = { kind: "bucket"; path: string } | { kind: "reject"; reason: string };

export function classifyDmMediaUrl(mediaUrl: unknown): DmMediaClass {
  if (typeof mediaUrl !== "string" || mediaUrl.length === 0 || mediaUrl.length > 512) {
    return { kind: "reject", reason: "empty_or_too_long" };
  }
  if (/^[a-z][a-z0-9+.-]*:/i.test(mediaUrl) || mediaUrl.startsWith("//")) {
    return { kind: "reject", reason: "external_url" };
  }
  if (!DM_PHOTO_PATH_RE.test(mediaUrl) || mediaUrl.includes("..")) {
    return { kind: "reject", reason: "not_a_dm_media_path" };
  }
  return { kind: "bucket", path: mediaUrl };
}
