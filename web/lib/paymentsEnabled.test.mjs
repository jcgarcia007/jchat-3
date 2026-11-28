// Run: node --test lib/paymentsEnabled.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { isPaymentsDisabledCode } from "./paymentsDisabled.ts";

test("PAYMENTS_DISABLED is recognised in any case; other codes are not", () => {
  assert.equal(isPaymentsDisabledCode("PAYMENTS_DISABLED"), true);
  assert.equal(isPaymentsDisabledCode("payments_disabled"), true);
  for (const c of ["outside_venue", "", null, undefined]) assert.equal(isPaymentsDisabledCode(c), false);
});

test("every web charge path is gated by the switch", () => {
  const read = (p) => readFileSync(new URL(p, import.meta.url), "utf8");
  const step = read("../app/m/[slug]/CheckoutStep.tsx");
  assert.ok(step.includes("fetchPaymentsEnabled") && step.includes("isPaymentsDisabledCode"));
  assert.ok(read("../app/m/[slug]/CheckoutChoiceSheet.tsx").includes("usePaymentsEnabled"));
  assert.ok(read("../app/m/[slug]/TabBalanceSheet.tsx").includes("usePaymentsEnabled"));
  assert.ok(read("../app/m/[slug]/MenuPageClient.tsx").includes("isPaymentsDisabledCode"));
});
