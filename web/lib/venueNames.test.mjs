// Run: node --test lib/venueNames.test.mjs  (Node 22.18+/24 strip the TypeScript types of the import below)
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { panelName, snapshotVenue, panelNameMap } from "./venueNames.ts";

const src = (p) => readFileSync(new URL(p, import.meta.url), "utf8");

test("panel label: nickname shows the @ beside it, other modes the name alone", () => {
  assert.equal(panelName({ id: "a", display_name: "Zorro", username: "ana", mode: "nickname" }), "Zorro (@ana)");
  assert.equal(panelName({ id: "a", display_name: "Ana Pérez", username: "ana", mode: "name" }), "Ana Pérez");
  assert.equal(panelName({ id: "a", display_name: "@ana", username: "ana", mode: "username" }), "@ana");
  assert.equal(panelName({ id: "a", display_name: null, username: "ana", mode: "name" }), "@ana");
  assert.equal(panelName({ id: "a", display_name: null, username: null, mode: "name" }), "");
});

const rows = [{ id: "a", display_name: "Zorro", username: "ana", mode: "nickname" }];
const pub = [{ id: "a", display_name: "Ana Pérez", username: "ana" }, { id: "b", display_name: null, username: "bo" }];
const db = (rpcResult) => ({
  rpc: async () => rpcResult,
  from: () => ({ select: () => ({ in: async () => ({ data: pub, error: null }) }) }),
});

test("names of a venue for staff; public profiles only when the server has no migration 301", async () => {
  assert.deepEqual(await panelNameMap(db({ data: rows, error: null }), "biz", ["a", "b"]), { a: "Zorro (@ana)" });
  assert.deepEqual(await panelNameMap(db({ data: null, error: { code: "PGRST202", message: "not found" } }), "biz", ["a", "b"]), { a: "Ana Pérez", b: "@bo" });
  // any other failure: no names (the screen shows its "unknown" word), never the real one of a nickname user
  assert.deepEqual(await panelNameMap(db({ data: null, error: { code: "P0001", message: "not_staff" } }), "biz", ["a"]), {});
});

test("a report snapshot says how the person was called at the venue", () => {
  assert.deepEqual(snapshotVenue({ venue: { business_name: "Bar", mode: "nickname", nickname: "Zorro", inferred: true } }), { name: "Bar", nickname: "Zorro", inferred: true });
  assert.equal(snapshotVenue({ venue: { business_name: "Bar", mode: "name", nickname: null } }), null);
  assert.equal(snapshotVenue(null), null);
});

test("the three staff screens and the reports queue use it", () => {
  for (const p of ["../components/dashboard/LiveChat.tsx", "../app/dashboard/match/page.tsx", "../app/dashboard/truth-or-dare/page.tsx"]) {
    assert.match(src(p), /panelNameMap\(/, p);
    assert.doesNotMatch(src(p), /from\("public_profiles"\)/, p);
  }
  assert.match(src("../components/super-admin/ReportsQueue.tsx"), /snapshotVenue\(r\.snapshot\)/);
  for (const l of ["es", "en"]) {
    const m = JSON.parse(src(`../messages/${l}.json`)).reportsAdmin;
    assert.ok(m.venueNickname && m.venueNicknameInferred, l);
  }
});
