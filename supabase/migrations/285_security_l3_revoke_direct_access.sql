-- 285 · Seguridad L3-3 (parte RESTRICTIVA: se aplica DESPUÉS de subir la web nueva y la 284)
-- ESTADO: APLICADA en producción el 2026-12-07 (Planning, MCP).
--   · reports: el dueño del local ya no lee la fila completa (reporter_id, details, admin_note, evidence…); usa owner_business_reports (284).
--   · admin_roles: authenticated deja de poder insertar / borrar / actualizar filas directamente (solo admin_grant_role / admin_revoke_role de la 284);
--     anon deja de tener privilegios sobre la tabla (ninguna política ni función suya la lee sin sesión; las funciones SECURITY DEFINER no dependen de ello).
-- La app móvil (build 20) no lee `reports`, `admin_roles` ni `security_logs` directamente (comprobado); la web antigua SÍ lo hacía → no aplicar antes de subir la web nueva.

drop policy if exists reports_read_owner on public.reports;

revoke insert, delete on public.admin_roles from authenticated;
revoke all on public.admin_roles from anon;
