// deno test --no-check supabase/functions/evidence-copy/handler_test.ts
import { type CopyQueueRow, handleEvidenceCopy, type HandlerDeps } from "./handler.ts";
import type { EvidenceEntry } from "../_shared/reportEvidence.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

const R = "11111111-1111-4111-8111-111111111111";
const Q1 = "22222222-2222-4222-8222-222222222221";
const Q2 = "22222222-2222-4222-8222-222222222222";
const U = "33333333-3333-4333-8333-333333333333";

interface World {
  rows: CopyQueueRow[];
  evidence: EvidenceEntry[];
  copies: string[];
  done: Array<{ id: string; entry: EvidenceEntry | null }>;
  removed: string[];
  errors: Array<{ ids: string[]; error: string }>;
}

function world(over: Partial<{ copyError: string; orphan: boolean; removeFails: boolean; rows: CopyQueueRow[]; evidence: EvidenceEntry[] }> = {}) {
  const w: World = {
    rows: over.rows ?? [{ id: Q1, report_id: R, bucket: "profile-media", path: `${U}/a.jpg` }],
    evidence: over.evidence ?? [],
    copies: [],
    done: [],
    removed: [],
    errors: [],
  };
  const deps: HandlerDeps = {
    secret: "s",
    loadRows: (ids) => Promise.resolve(w.rows.filter((r) => ids.includes(r.id))),
    getEvidence: () => Promise.resolve(w.evidence),
    storage: {
      from: (bucket) => ({
        copy: (from, to, options) => {
          w.copies.push(`${bucket}:${from}->${options?.destinationBucket}:${to}`);
          return Promise.resolve({ error: over.copyError && from.endsWith("a.jpg") ? { message: over.copyError } : null });
        },
      }),
    },
    done: (id, entry) => {
      w.done.push({ id, entry });
      return Promise.resolve(over.orphan ?? false);
    },
    removeOriginal: (bucket, path) => {
      w.removed.push(`${bucket}:${path}`);
      return Promise.resolve({ error: over.removeFails ? { message: "x" } : null });
    },
    markError: (ids, error) => {
      w.errors.push({ ids, error });
      return Promise.resolve();
    },
    now: () => new Date("2026-12-15T00:00:00Z"),
  };
  return { w, deps };
}

const post = (ids: string[], secret = "s") => new Request("http://x/", { method: "POST", headers: { "x-push-secret": secret }, body: JSON.stringify({ ids }) });

Deno.test("evidence-copy: wrong secret does nothing", async () => {
  const { w, deps } = world();
  assert((await handleEvidenceCopy(post([Q1], "bad"), deps)).status === 401, "401");
  assert(w.copies.length === 0 && w.done.length === 0, "nothing");
});

Deno.test("evidence-copy: copies to report-evidence/<report>/<bucket>/<path>, records it and keeps a referenced original", async () => {
  const { w, deps } = world();
  const res = await handleEvidenceCopy(post([Q1]), deps);
  assert(res.status === 200, "200");
  assert(w.copies[0] === `profile-media:${U}/a.jpg->report-evidence:${R}/profile-media/${U}/a.jpg`, w.copies[0]);
  assert(w.done[0].entry?.src_path === `${U}/a.jpg` && w.done[0].entry?.path === `${R}/profile-media/${U}/a.jpg`, "entry");
  assert(w.removed.length === 0, "not removed");
});

Deno.test("evidence-copy: removes an original the database says is orphaned (and retries the removal once)", async () => {
  const ok = world({ orphan: true });
  await handleEvidenceCopy(post([Q1]), ok.deps);
  assert(ok.w.removed.length === 1, "removed");
  const bad = world({ orphan: true, removeFails: true });
  const res = await handleEvidenceCopy(post([Q1]), bad.deps);
  assert(bad.w.removed.length === 2 && res.status === 200, "retried");
});

Deno.test("evidence-copy: a failed copy keeps the row (no done), with a generic error, and the next row still runs", async () => {
  const rows = [{ id: Q1, report_id: R, bucket: "profile-media", path: `${U}/a.jpg` }, { id: Q2, report_id: R, bucket: "profile-media", path: `${U}/b.jpg` }];
  const { w, deps } = world({ rows, copyError: "boom /secret/path" });
  const body = await (await handleEvidenceCopy(post([Q1, Q2]), deps)).json();
  assert(body.failed === 1 && body.copied === 1, JSON.stringify(body));
  assert(w.errors.length === 1 && w.errors[0].error === "copy_failed", "generic");
  assert(w.done.length === 1 && w.done[0].id === Q2, "only the copied one leaves the queue");
});

Deno.test("evidence-copy: already recorded (delete-account got there first) → no copy, leaves the queue", async () => {
  const evidence = [{ bucket: "report-evidence", path: `${R}/profile-media/${U}/a.jpg`, src_bucket: "profile-media", src_path: `${U}/a.jpg`, copied_at: "x" }];
  const { w, deps } = world({ evidence });
  await handleEvidenceCopy(post([Q1]), deps);
  assert(w.copies.length === 0 && w.done.length === 1 && w.done[0].entry === null, "no copy");
});

Deno.test("evidence-copy: a destination that already exists is recorded; an unknown bucket or traversal is never copied", async () => {
  const again = world({ copyError: "The resource already exists" });
  await handleEvidenceCopy(post([Q1]), again.deps);
  assert(again.w.done.length === 1 && again.w.done[0].entry !== null, "recorded");
  const rows = [{ id: Q1, report_id: R, bucket: "verification-selfies", path: `${U}/a.jpg` }, { id: Q2, report_id: R, bucket: "post-media", path: `${U}/../a.jpg` }];
  const bad = world({ rows });
  await handleEvidenceCopy(post([Q1, Q2]), bad.deps);
  assert(bad.w.copies.length === 0 && bad.w.done.length === 0 && bad.w.errors.length === 2, "invalid rows");
});
