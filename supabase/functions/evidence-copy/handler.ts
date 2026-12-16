/**
 * JChat 3.0 — E6g: copies the files named by a report to the private `report-evidence` bucket as soon as the report exists (queue
 * evidence_copy_queue, migration 306), so they survive whatever happens to the original afterwards. Import-free apart from the shared helpers, so
 * a Deno test can drive it with fakes.
 *
 * Called only by the database (the trigger of a new report, and the cron evidence_copy_retry()) through pg_net with { ids: [...] } (queue rows)
 * and the x-push-secret header. For each row that still exists:
 *   - the file is copied to report-evidence/<report_id>/<bucket>/<path> (a copy already recorded, e.g. by delete-account, is not repeated);
 *   - evidence_copy_done() records it in reports.evidence, removes the queue row (which lifts the delete block on the original) and says whether
 *     the original is now an orphan (rejected Match photo, or the reported content was deleted and nothing references the file); then it is removed.
 * A failed copy keeps the row (the original stays protected) with a GENERIC last_error (never a path); the cron retries with backoff.
 */

import { safeEqual } from "../_shared/safeEqual.ts";
import {
  EVIDENCE_BUCKET,
  type EvidenceEntry,
  evidencePath,
  type EvidenceStorageBucketApi,
  isAlreadyThere,
  planRows,
} from "../_shared/reportEvidence.ts";

export const MAX_IDS = 50;

export interface CopyQueueRow {
  id: string;
  report_id: string;
  bucket: string;
  path: string;
}

export interface HandlerDeps {
  /** PUSH_WEBHOOK_SECRET; undefined = the function is not configured. */
  secret: string | undefined;
  /** Queue rows by id (unknown ids simply do not come back). */
  loadRows(ids: string[]): Promise<CopyQueueRow[]>;
  /** reports.evidence of one report. Throws when it cannot know. */
  getEvidence(reportId: string): Promise<EvidenceEntry[]>;
  storage: { from(bucket: string): EvidenceStorageBucketApi };
  /** evidence_copy_done(): records the entry (null = already recorded), drops the queue row; true = the original must be removed. */
  done(queueId: string, entry: EvidenceEntry | null): Promise<boolean>;
  removeOriginal(bucket: string, path: string): Promise<{ error: { message: string } | null }>;
  markError(ids: string[], error: string): Promise<void>;
  now?: () => Date;
}

const JSON_HEADERS = { "Content-Type": "application/json" };
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

export async function handleEvidenceCopy(req: Request, deps: HandlerDeps): Promise<Response> {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  if (!deps.secret) {
    console.error("[evidence-copy] PUSH_WEBHOOK_SECRET is not configured");
    return json({ error: "Internal server error" }, 500);
  }
  if (!safeEqual(req.headers.get("x-push-secret") ?? "", deps.secret)) return json({ error: "Unauthorized" }, 401);

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Invalid JSON body" }, 400);
  }
  const raw = body && typeof body === "object" ? (body as { ids?: unknown }).ids : null;
  if (!Array.isArray(raw)) return json({ error: "Invalid request" }, 400);
  const ids = [...new Set(raw.filter((v): v is string => typeof v === "string" && UUID_RE.test(v)))].slice(0, MAX_IDS);
  if (ids.length === 0) return json({ copied: 0, removed: 0, failed: 0 });

  let rows: CopyQueueRow[];
  try {
    rows = (await deps.loadRows(ids)).filter((r) => ids.includes(r.id));
  } catch {
    console.error("[evidence-copy] queue load failed");
    return json({ error: "Internal server error" }, 500);
  }

  const now = deps.now ?? (() => new Date());
  let copied = 0;
  let removed = 0;
  let failed = 0;
  // One row at a time: a failure never stops the others.
  for (const row of rows) {
    try {
      const planned = planRows([{ report_id: row.report_id, content_type: "", src_bucket: row.bucket, src_path: row.path }]);
      if (planned.length !== 1) {
        await deps.markError([row.id], "invalid_row");
        failed += 1;
        continue;
      }
      const recorded = (await deps.getEvidence(row.report_id)).some((e) => e.src_bucket === row.bucket && e.src_path === row.path);
      let entry: EvidenceEntry | null = null;
      if (!recorded) {
        const dest = evidencePath(planned[0]);
        const { error } = await deps.storage.from(row.bucket).copy(row.path, dest, { destinationBucket: EVIDENCE_BUCKET });
        if (error && !isAlreadyThere(error.message)) {
          await deps.markError([row.id], "copy_failed");
          failed += 1;
          continue;
        }
        entry = { bucket: EVIDENCE_BUCKET, path: dest, src_bucket: row.bucket, src_path: row.path, copied_at: now().toISOString() };
        copied += 1;
      }
      if (!(await deps.done(row.id, entry))) continue;
      let { error } = await deps.removeOriginal(row.bucket, row.path);
      if (error) ({ error } = await deps.removeOriginal(row.bucket, row.path));
      if (error) console.error(`[evidence-copy] the original of a copied file could not be removed (${row.bucket})`);
      else removed += 1;
    } catch {
      console.error("[evidence-copy] a queue row failed");
      failed += 1;
      try {
        await deps.markError([row.id], "unexpected_error");
      } catch { /* the row stays; the cron retries */ }
    }
  }
  console.log(`[evidence-copy] copied ${copied}, originals removed ${removed}, failed ${failed}`);
  return json({ copied, removed, failed });
}
