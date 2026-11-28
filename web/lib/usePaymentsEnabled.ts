"use client";

import { useEffect, useState } from "react";
import { fetchPaymentsEnabled, type PaymentsEnabled } from "./paymentsEnabled";

/** Estado del interruptor de pagos: null mientras carga o si no se pudo leer (no bloquea). */
export function usePaymentsEnabled(): PaymentsEnabled {
  const [value, setValue] = useState<PaymentsEnabled>(null);
  useEffect(() => {
    let alive = true;
    void fetchPaymentsEnabled().then((v) => {
      if (alive) setValue(v);
    });
    return () => {
      alive = false;
    };
  }, []);
  return value;
}
