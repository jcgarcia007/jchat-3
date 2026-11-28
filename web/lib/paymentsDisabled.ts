/** Código de error (en minúsculas) con el que las funciones rechazan un cobro con los pagos apagados (HTTP 503). */
export const PAYMENTS_DISABLED_CODE = "payments_disabled";

/** true si el código de error de una función es PAYMENTS_DISABLED (en cualquier capitalización). */
export function isPaymentsDisabledCode(code: string | null | undefined): boolean {
  return (code ?? "").toLowerCase() === PAYMENTS_DISABLED_CODE;
}
