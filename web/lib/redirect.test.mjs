// Run: node --test lib/redirect.test.mjs  (Node 22.18+/24 strip the TypeScript types of the import below)
import { test } from "node:test";
import assert from "node:assert/strict";
import { isSafeRedirectPath } from "./redirect.ts";

test("legitimate internal paths pass", () => {
  for (const ok of ["/", "/dashboard", "/b/x?y=1", "/dashboard/menu#top", "/b/caf%C3%A9", "/a/b//c"]) {
    assert.equal(isSafeRedirectPath(ok), true, ok);
  }
});

test("open-redirect vectors are rejected", () => {
  const bad = [
    "/\t/evil", "/\n/evil", "/\r/evil", "/\\evil", "//evil", "///evil", "/%09/evil", "/%0a/evil",
    "/%0d/evil", "/%5cevil", "/%2fevil", "/%2f/evil", "//%2fevil", "/%252f%252fevil", "/ /evil",
    "/%20/evil", "/a b", "/\u0000x", "/%00", "/%zz", "https://evil.com", "javascript:alert(1)",
    "", "evil", "/\\/evil", "/​/evil",
  ];
  for (const b of bad) assert.equal(isSafeRedirectPath(b), false, JSON.stringify(b));
  for (const b of [null, undefined, 5]) assert.equal(isSafeRedirectPath(b), false);
});
