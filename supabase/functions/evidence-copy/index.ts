/**
 * JChat 3.0 — E6g: evidence-copy Edge Function (see handler.ts). Runtime: Deno. JWT verification is off (config.toml): every POST must carry
 * x-push-secret = PUSH_WEBHOOK_SECRET.
 *
 * Deploy (BEFORE applying migration 306, together with delete-account and moderate-match-photo):
 *   supabase functions deploy evidence-copy --project-ref klfsgcfoahdtkojyqspd --no-verify-jwt
 *
 * Secrets: PUSH_WEBHOOK_SECRET (shared with send-push, outbound-emails, evidence-purge and chat-media-purge); SUPABASE_URL / SB_SECRET_KEY are injected.
 */

import { createAdminClient } from "../_shared/supabaseAdmin.ts";
import type { EvidenceEntry } from "../_shared/reportEvidence.ts";
import { type CopyQueueRow, handleEvidenceCopy, type HandlerDeps } from "./handler.ts";

Deno.serve((req: Request): Promise<Response> => {
  const admin = createAdminClient();
  const deps: HandlerDeps = {
    secret: Deno.env.get("PUSH_WEBHOOK_SECRET"),
    async loadRows(ids) {
      const { data, error } = await admin.from("evidence_copy_queue").select("id, report_id, bucket, path").in("id", ids);
      if (error) throw new Error("queue_load_failed");
      return (data ?? []) as CopyQueueRow[];
    },
    async getEvidence(reportId) {
      const { data, error } = await admin.from("reports").select("evidence").eq("id", reportId).maybeSingle();
      if (error) throw new Error("evidence_read_failed");
      const list = (data as { evidence?: unknown } | null)?.evidence;
      return Array.isArray(list) ? (list as EvidenceEntry[]) : [];
    },
    storage: admin.storage,
    async done(queueId, entry) {
      const { data, error } = await admin.rpc("evidence_copy_done", { p_queue_id: queueId, p_entry: entry });
      if (error) throw new Error("done_failed");
      return data === true;
    },
    removeOriginal: (bucket, path) => admin.storage.from(bucket).remove([path]),
    async markError(ids, text) {
      await admin.from("evidence_copy_queue").update({ last_error: text }).in("id", ids);
    },
  };
  return handleEvidenceCopy(req, deps);
});
