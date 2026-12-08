-- 288 · Seguridad L4-2 (parte RESTRICTIVA: se aplica DESPUÉS de subir la web nueva y la 287)
-- ESTADO: APLICADA en producción el 2026-12-07 (Planning, MCP).
--   · security_logs: authenticated se queda solo con SELECT. Todo lo que escribe en la tabla es SECURITY DEFINER (admin_*, owner_close_business, retention_purge,
--     orders_auto_settle, photo_moderation_alert, review_*, create_promo_code, record_affiliate_payout, affiliates_admin_audit…) o service_role (Edge Functions),
--     y ninguna de las dos cosas depende de los privilegios de authenticated. Antes tenía INSERT, DELETE y MAINTAIN (sin política de escritura: la RLS lo rechazaba).
--   · promo_codes: authenticated pierde el DELETE directo; borrar pasa por admin_delete_promo_code (287), que deja el rastro. La web vieja borra con
--     `delete` directo: no aplicar antes de subir la web nueva.
--   · disputes: anon pierde su SELECT (la RLS ya no le dejaba ver filas; nada sin sesión lee la tabla).
-- Re-ejecutable, sin tocar datos.

revoke all on public.security_logs from authenticated;
grant select on public.security_logs to authenticated;

revoke delete on public.promo_codes from authenticated;

revoke all on public.disputes from anon;
