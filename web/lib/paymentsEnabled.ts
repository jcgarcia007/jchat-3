/**
 * JChat 3.0 — Interruptor global de pagos en la app (Lote H, migración 279).
 *
 * Fuente: RPC `platform_payments_enabled()` (boolean, ejecutable por anon). El servidor es la defensa real
 * (las funciones responden 503 `PAYMENTS_DISABLED`); esto solo evita que el cliente intente cobrar y muestra el aviso.
 *
 *  - true  → pagos encendidos
 *  - false → apagados: aviso + botón de pago desactivado, sin llamar a Stripe (fallo cerrado)
 *  - null  → no se pudo leer (red/RPC): NO se bloquea; la función del servidor decide
 */
import { isSupabaseConfigured } from "./supabase";
import { untypedDb } from "./untypedDb";

export type PaymentsEnabled = boolean | null;

export { PAYMENTS_DISABLED_CODE, isPaymentsDisabledCode } from "./paymentsDisabled";
const TTL_MS = 30_000;

let cache: { at: number; value: PaymentsEnabled } | null = null;
let inflight: Promise<PaymentsEnabled> | null = null;

/** Lee el interruptor con caché corta (30 s) y una sola petición en vuelo. Nunca lanza. */
export function fetchPaymentsEnabled(force = false): Promise<PaymentsEnabled> {
  if (!isSupabaseConfigured) return Promise.resolve(null);
  if (!force && cache && Date.now() - cache.at < TTL_MS) return Promise.resolve(cache.value);
  if (inflight) return inflight;
  inflight = (async (): Promise<PaymentsEnabled> => {
    try {
      const { data, error } = await untypedDb.rpc("platform_payments_enabled");
      const value: PaymentsEnabled = error || typeof data !== "boolean" ? null : data;
      // Un fallo de lectura no se cachea: se reintenta en el próximo uso.
      if (value !== null) cache = { at: Date.now(), value };
      return value;
    } catch {
      return null;
    } finally {
      inflight = null;
    }
  })();
  return inflight;
}

/** Marca el interruptor como apagado (una función respondió PAYMENTS_DISABLED). */
export function markPaymentsDisabled(): void {
  cache = { at: Date.now(), value: false };
}

/** Test seam. */
export function _resetPaymentsEnabledCache(): void {
  cache = null;
  inflight = null;
}
