/**
 * JChat 3.0 — platform payments switch (Lote H, A8).
 *
 * Launch decision (option A): payments are OFF in the app until `platform_flags.payments_enabled` is true.
 * Every charge path calls `paymentsGate` BEFORE it creates anything in Stripe (customer, PaymentIntent,
 * SetupIntent, Terminal intent…). Fail closed: if the flag cannot be read for ANY reason (table missing, DB
 * error, no row, client cannot be built) the answer is "off".
 *
 * Contract with migration 279: table `platform_flags` (single row, column `payments_enabled boolean not null
 * default false`). Read here with the service-role client; the app reads the RPC `platform_payments_enabled()`.
 *
 * The module is dependency-free on purpose (no supabase-js import) so it can be unit-tested with a fake client.
 */

/** Stable code the apps and the web match on. */
export const PAYMENTS_DISABLED_CODE = "PAYMENTS_DISABLED";

/** Just enough of the supabase-js query builder for one single-row read. */
export interface FlagsReader {
  from(table: string): {
    select(columns: string): {
      limit(n: number): {
        maybeSingle(): PromiseLike<{ data: { payments_enabled?: unknown } | null; error: unknown }>;
      };
    };
  };
}

/** true ONLY when the single row says `payments_enabled === true`. Anything else is OFF. */
export async function readPaymentsEnabled(getClient: () => FlagsReader): Promise<boolean> {
  try {
    const { data, error } = await getClient()
      .from("platform_flags")
      .select("payments_enabled")
      .limit(1)
      .maybeSingle();
    if (error || !data) return false;
    return data.payments_enabled === true;
  } catch {
    return false;
  }
}

/** The standard 503 body+status, with the CORS headers of the calling function. */
export function paymentsDisabledResponse(cors: Record<string, string>): Response {
  return new Response(
    JSON.stringify({ error: PAYMENTS_DISABLED_CODE, code: PAYMENTS_DISABLED_CODE }),
    { status: 503, headers: { "Content-Type": "application/json", ...cors } },
  );
}

/** null when payments are on (go ahead); the 503 Response when off. Call BEFORE touching Stripe. */
export async function paymentsGate(
  getClient: () => FlagsReader,
  cors: Record<string, string>,
): Promise<Response | null> {
  return (await readPaymentsEnabled(getClient)) ? null : paymentsDisabledResponse(cors);
}
