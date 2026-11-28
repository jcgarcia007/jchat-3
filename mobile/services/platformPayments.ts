/**
 * JChat 3.0 — is the platform taking payments in the app? (Lote H.)
 *
 * Asks the RPC `platform_payments_enabled()` (migration 279; boolean; callable by anon and authenticated) and keeps the answer for a
 * minute (utils/paymentsSwitch.ts). Only a server answer of "off" blocks anything: a failed read (network, RPC not deployed) is
 * "unknown" and the payment functions themselves refuse with PAYMENTS_DISABLED while it is off, so the server stays the real defence.
 */

import { isSupabaseConfigured, supabase } from './supabase';
import { createPaymentsSwitch } from '../utils/paymentsSwitch';

const listeners = new Set<() => void>();

const paymentsSwitch = createPaymentsSwitch({
  read: async () => {
    const { data, error } = await supabase.rpc('platform_payments_enabled');
    if (error) throw error;
    return data;
  },
});

/** True only when the server said payments are off. Never throws. */
export async function arePaymentsOff(): Promise<boolean> {
  if (!isSupabaseConfigured) return false;
  return (await paymentsSwitch.check()) === 'off';
}

/** A payment function answered PAYMENTS_DISABLED: remember it and tell the screens that follow the switch. */
export function notePaymentsDisabled(): void {
  paymentsSwitch.noteDisabled();
  listeners.forEach((fn) => fn());
}

export function subscribePaymentsOff(fn: () => void): () => void {
  listeners.add(fn);
  return () => {
    listeners.delete(fn);
  };
}
