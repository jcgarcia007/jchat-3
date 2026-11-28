/**
 * Are in-app payments off on the server right now? (Lote H.) `true` only when the server said so: while the answer is loading or
 * cannot be read this is `false` (nothing is blocked; the payment functions refuse by themselves). Cached for a minute.
 */

import { useEffect, useState } from 'react';

import { arePaymentsOff, subscribePaymentsOff } from '../services/platformPayments';

export function usePaymentsOff(): boolean {
  const [off, setOff] = useState(false);
  useEffect(() => {
    let alive = true;
    const refresh = () => {
      void arePaymentsOff().then((v) => {
        if (alive) setOff(v);
      });
    };
    refresh();
    const unsubscribe = subscribePaymentsOff(refresh);
    return () => {
      alive = false;
      unsubscribe();
    };
  }, []);
  return off;
}
