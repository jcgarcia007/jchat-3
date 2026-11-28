/**
 * JChat 3.0 — the platform's payments switch (Lote H), pure logic: no I/O, runs in Node tests.
 *
 * The server owns it: `platform_payments_enabled()` (migration 279) answers a boolean, and the payment functions (payments, guest-pay,
 * guest-tab, tab-pay, terminal) answer HTTP 503 { error: 'PAYMENTS_DISABLED' } before creating anything in Stripe while it is off.
 * The app only asks (short cache) so it can show the existing "this venue does not take in-app payments" notice with the pay button
 * disabled instead of letting the person walk into an error. The server stays the real defence: if the read cannot be made (network,
 * RPC not deployed yet) the answer is "unknown" and nothing is blocked.
 */

export const PAYMENTS_DISABLED_CODE = 'PAYMENTS_DISABLED';
export const PAYMENTS_SWITCH_TTL_MS = 60_000;
/** An unknown answer (the read failed) is not retried on every render: wait this long before asking again. */
export const PAYMENTS_SWITCH_UNKNOWN_TTL_MS = 10_000;

const TOKEN = /(^|[^A-Za-z0-9_])PAYMENTS_DISABLED($|[^A-Za-z0-9_])/i;

/** Is this error / response body the server's PAYMENTS_DISABLED answer? Looks at `code`, `error` and `message` (the function body is { error }). */
export function isPaymentsDisabledError(value: unknown): boolean {
  if (!value || typeof value !== 'object') return typeof value === 'string' && TOKEN.test(value);
  const v = value as { code?: unknown; error?: unknown; message?: unknown };
  return [v.code, v.error, v.message].some((s) => typeof s === 'string' && TOKEN.test(s));
}

export type PaymentsSwitchState = 'on' | 'off' | 'unknown';

export interface PaymentsSwitch {
  /** 'off' only when the server said so; 'unknown' when it could not be read. */
  check(): Promise<PaymentsSwitchState>;
  /** A payment function answered PAYMENTS_DISABLED: remember it for a while. */
  noteDisabled(): void;
  reset(): void;
}

/**
 * `read` resolves to the RPC's boolean, or rejects. A rejection that is itself PAYMENTS_DISABLED counts as off; any other rejection
 * (network, RPC missing) is 'unknown'. A non-boolean answer is 'unknown' too.
 */
export function createPaymentsSwitch(opts: { read: () => Promise<unknown>; now?: () => number; ttlMs?: number; unknownTtlMs?: number }): PaymentsSwitch {
  const now = opts.now ?? Date.now;
  const ttl = opts.ttlMs ?? PAYMENTS_SWITCH_TTL_MS;
  const unknownTtl = opts.unknownTtlMs ?? PAYMENTS_SWITCH_UNKNOWN_TTL_MS;
  let cached: { state: PaymentsSwitchState; until: number } | null = null;
  let inFlight: Promise<PaymentsSwitchState> | null = null;

  const fetchState = async (): Promise<PaymentsSwitchState> => {
    try {
      const value = await opts.read();
      if (value === true) return 'on';
      if (value === false) return 'off';
      return 'unknown';
    } catch (error) {
      return isPaymentsDisabledError(error) ? 'off' : 'unknown';
    }
  };

  return {
    async check() {
      if (cached && now() < cached.until) return cached.state;
      if (!inFlight) {
        inFlight = fetchState().then((state) => {
          cached = { state, until: now() + (state === 'unknown' ? unknownTtl : ttl) };
          return state;
        }).finally(() => {
          inFlight = null;
        });
      }
      return inFlight;
    },
    noteDisabled() {
      cached = { state: 'off', until: now() + ttl };
    },
    reset() {
      cached = null;
    },
  };
}
