// WEB-C1 (2026-12-08): the hCaptcha challenge (child of <body>, z-index 2147483647) was hidden behind the custom-plan form because the form was a
// native modal <dialog> (top layer). Run from web/:  node --test scripts/captcha-dialog.test.mjs   (Node 22.18+/24 strip the TypeScript types)
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test, { mock } from "node:test";
import { CAPTCHA_TIMEOUT_MS, getTokenWithTimeout, nextTabTarget } from "../lib/captchaToken.ts";

const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), "utf8");
const never = () => new Promise(() => {});

test("(b) a getToken() that never settles gives up as 'failed' after the limit and cancels the pending execute", async () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    let cancelled = 0;
    const p = getTokenWithTimeout(never, () => cancelled++, CAPTCHA_TIMEOUT_MS);
    mock.timers.tick(CAPTCHA_TIMEOUT_MS - 1);
    assert.equal(cancelled, 0, "must not fire early");
    mock.timers.tick(1);
    assert.deepEqual(await p, { status: "failed" });
    assert.equal(cancelled, 1);
  } finally {
    mock.timers.reset();
  }
});

test("the limit is generous enough to solve a visible challenge (>= 60 s) and bounded (<= 5 min)", () => {
  assert.ok(CAPTCHA_TIMEOUT_MS >= 60_000 && CAPTCHA_TIMEOUT_MS <= 300_000);
});

test("(c) a rejected getToken() resolves 'failed' (the form shows errorCaptcha and the button is enabled again)", async () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    assert.deepEqual(await getTokenWithTimeout(() => Promise.reject(new Error("challenge-closed")), () => {}), { status: "failed" });
  } finally {
    mock.timers.reset();
  }
});

test("results 'ok', 'disabled' and 'failed' of getToken() pass through untouched and the timer is cleared", async () => {
  mock.timers.enable({ apis: ["setTimeout"] });
  try {
    let cancelled = 0;
    for (const r of [{ status: "ok", token: "t" }, { status: "disabled" }, { status: "failed" }]) {
      assert.deepEqual(await getTokenWithTimeout(() => Promise.resolve(r), () => cancelled++), r);
    }
    mock.timers.tick(CAPTCHA_TIMEOUT_MS * 2);
    assert.equal(cancelled, 0, "a settled answer must not be cancelled later");
  } finally {
    mock.timers.reset();
  }
});

test("focus trap: wraps at both ends, brings in focus from outside, lets the browser move in the middle", () => {
  const els = ["a", "b", "c"];
  assert.equal(nextTabTarget(els, "c", false), "a");
  assert.equal(nextTabTarget(els, "a", true), "c");
  assert.equal(nextTabTarget(els, "b", false), null);
  assert.equal(nextTabTarget(els, "b", true), null);
  assert.equal(nextTabTarget(els, "x", false), "a");
  assert.equal(nextTabTarget(els, null, true), "c");
  assert.equal(nextTabTarget([], null, false), null);
});

test("(a) the custom-plan form is not in the top layer: no <dialog>/showModal, overlay z-index far below hCaptcha's 2147483647", () => {
  const src = read("components/pricing/CustomPlanForm.tsx");
  assert.ok(!/showModal\s*\(/.test(src), "showModal() puts the form above the challenge");
  assert.ok(!/<dialog[\s>]/.test(src) && !/<\/dialog>/.test(src), "no native <dialog> element");
  assert.match(src, /role="dialog"/);
  assert.match(src, /aria-modal=\{challengeOpen \? "false" : "true"\}/, "aria-modal true, but false while the (outside) challenge is open so assistive tech can reach it");
  assert.match(src, /aria-labelledby="pb-form-title"/);
  const z = Number(/\.pb-overlay\s*\{[^}]*z-index:\s*(\d+)/.exec(src)?.[1]);
  assert.ok(Number.isFinite(z) && z < 2_000_000_000, `overlay z-index ${z}`);
  assert.ok(!/popover/.test(src), "popover also uses the top layer");
  assert.match(src, /getTokenWithTimeout\(/, "the submit must go through the timeout wrapper");
});

test("(a) InvisibleCaptcha: other uses are unchanged (no challenge container passed; open/close callbacks are optional)", () => {
  const src = read("components/InvisibleCaptcha.tsx");
  assert.ok(!/challenge-container|challengeContainer/.test(src));
  assert.match(src, /onOpen=\{props\.onChallengeOpen\}/);
  assert.match(src, /onClose=\{props\.onChallengeClose\}/);
  assert.match(src, /size="invisible"/);
});

test("no other component that uses InvisibleCaptcha opens a native modal dialog or a popover (top layer)", () => {
  for (const f of [
    "app/auth/login/page.tsx", "app/auth/register/page.tsx", "app/forgot-password/page.tsx", "app/m/[slug]/CheckoutStep.tsx",
    "app/m/[slug]/NoCodeSheet.tsx", "app/m/[slug]/TabCodeSheet.tsx", "components/c/GuestWaiterSheet.tsx",
  ]) {
    const src = read(f);
    assert.ok(!/showModal\s*\(|<dialog[\s>]|popover|\binert\b/.test(src), f);
  }
});
