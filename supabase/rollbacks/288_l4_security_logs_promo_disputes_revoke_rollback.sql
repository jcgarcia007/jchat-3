-- Rollback de 288. DESTRUCTIVO en el sentido de seguridad (reabre permisos): lo ejecuta Juan en el SQL Editor. No toca datos.
-- Devuelve los privilegios que lista el baseline 245 para estas tablas (la 288 quita más de lo que usaba nadie). Solo si la web vieja
-- (que borra códigos con `delete` directo) sigue en producción.

grant insert, delete, references, trigger, truncate, maintain on public.security_logs to authenticated;
grant delete on public.promo_codes to authenticated;
grant select, maintain on public.disputes to anon;
