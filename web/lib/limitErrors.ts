/**
 * Which server limit refused a write (migrations 308, 311 and 312). Same code as mobile/utils/limitErrors.ts (a test keeps them equal).
 * Exact matches only: any other error must keep its own message.
 */
export type LimitKind = 'rate_limit' | 'media_refused';

// The source guards: publications and profile (312), room messages and DMs.
const FILE_SOURCE = /^(message_|dm_)?media_source_invalid$/;
// Constraint names of the 308 that are about a file address (its length or how many there are), not about a text.
const FILE_CONSTRAINT = /violates check constraint "\w+_(media_url|media_urls|voice_url|avatar_url|cover_url|photos_path)(_too_long|_too_many_media)"/;

export function limitKind(err: unknown): LimitKind | null {
  if (!err || typeof err !== 'object') return null;
  const { code, message } = err as { code?: unknown; message?: unknown };
  if (typeof message !== 'string') return null;
  if (code === 'P0001' && message === 'rate_limit') return 'rate_limit';
  if (code === '23514' && (FILE_SOURCE.test(message) || FILE_CONSTRAINT.test(message))) return 'media_refused';
  return null;
}
