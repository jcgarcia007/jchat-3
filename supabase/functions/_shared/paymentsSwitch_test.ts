import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { paymentsGate, readPaymentsEnabled, type FlagsReader } from "./paymentsSwitch.ts";

const CORS = { "Access-Control-Allow-Origin": "*", "X-Test": "1" };

function fake(result: { data: { payments_enabled?: unknown } | null; error: unknown }, seen?: string[]): FlagsReader {
  return {
    from: (t) => {
      seen?.push(t);
      return { select: () => ({ limit: () => ({ maybeSingle: () => Promise.resolve(result) }) }) };
    },
  };
}

Deno.test("flag true -> enabled, gate lets the call through", async () => {
  const seen: string[] = [];
  const c = fake({ data: { payments_enabled: true }, error: null }, seen);
  assertEquals(await readPaymentsEnabled(() => c), true);
  assertEquals(await paymentsGate(() => c, CORS), null);
  assertEquals(seen[0], "platform_flags");
});

Deno.test("flag false -> 503 PAYMENTS_DISABLED with the function's CORS headers", async () => {
  const res = await paymentsGate(() => fake({ data: { payments_enabled: false }, error: null }), CORS);
  assertEquals(res?.status, 503);
  assertEquals(await res?.json(), { error: "PAYMENTS_DISABLED", code: "PAYMENTS_DISABLED" });
  assertEquals(res?.headers.get("Access-Control-Allow-Origin"), "*");
  assertEquals(res?.headers.get("X-Test"), "1");
  assertEquals(res?.headers.get("Content-Type"), "application/json");
});

Deno.test("fail closed: no row, DB error, non-boolean, thrown error, client factory throws", async () => {
  assertEquals(await readPaymentsEnabled(() => fake({ data: null, error: null })), false);
  assertEquals(await readPaymentsEnabled(() => fake({ data: null, error: { message: "relation does not exist" } })), false);
  assertEquals(await readPaymentsEnabled(() => fake({ data: { payments_enabled: "true" }, error: null })), false);
  assertEquals(await readPaymentsEnabled(() => fake({ data: { payments_enabled: 1 }, error: null })), false);
  assertEquals(await readPaymentsEnabled(() => fake({ data: {}, error: null })), false);
  const boom: FlagsReader = { from: () => { throw new Error("boom"); } };
  assertEquals(await readPaymentsEnabled(() => boom), false);
  assertEquals(await readPaymentsEnabled(() => { throw new Error("missing key"); }), false);
  assertEquals((await paymentsGate(() => boom, CORS))?.status, 503);
});
