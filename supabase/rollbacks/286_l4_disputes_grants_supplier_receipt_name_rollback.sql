-- Rollback de 286. Lo ejecuta Juan en el SQL Editor (reabre permisos: DESTRUCTIVO en el sentido de seguridad). No toca datos.
-- Orden inverso: función del recibo, permiso de supplier_id, privilegios de las dos tablas, disparador y política de disputas.

drop function if exists public.owner_set_employee_receipt_name(uuid, text);

revoke update (supplier_id) on public.menu_items from authenticated;

grant select, references, trigger, truncate, maintain on public.security_logs to anon;
-- Estado previo = el que dejó la 285 (authenticated sin INSERT/DELETE; anon sin nada): se devuelve eso, no el del baseline.
grant references, trigger, truncate, maintain on public.admin_roles to authenticated;

drop trigger if exists trg_disputes_client_insert_guard on public.disputes;
drop function if exists public.disputes_client_insert_guard();
drop policy if exists "l4 own order insert" on public.disputes;
drop function if exists public.order_belongs_to_user(uuid, uuid);
