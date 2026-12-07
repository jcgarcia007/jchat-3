-- 286 · Seguridad L4-1: disputas atadas a pedido propio, permisos sobrantes, proveedor de artículo, nombre del empleado en el recibo
-- ESTADO: APLICADA en producción el 2026-12-07 (Planning, MCP). Hallazgos: P03A-03 · permisos sobrantes (security_logs, admin_roles) · asignar proveedor · P05D-03.
-- Aditiva en lo que hace la web nueva (grant de columna, función nueva) y restrictiva en lo demás; sin drop/delete/truncate y sin tocar ningún dato.
-- Re-ejecutable. La web VIEJA no la necesita ni se rompe con ella (ver el informe: orden de despliegue).

-- ─────────────────────────── 2. disputes (P03A-03) ───────────────────────────
-- Nadie (web ni build 20) inserta disputas hoy: la tabla solo se lee y el dueño cambia status/resolution. Se cierra el INSERT directo igualmente.
-- SECURITY DEFINER: el cliente puede no ver el pedido por su RLS; solo responde sí/no sobre ids que el llamante ya conoce.
create or replace function public.order_belongs_to_user(p_order uuid, p_user uuid) returns boolean
  language sql stable security definer set search_path = '' as $$
  select p_user is not null and exists (select 1 from public.orders o where o.id = p_order and o.user_id = p_user);
$$;
revoke all on function public.order_belongs_to_user(uuid, uuid) from public, anon;
grant execute on function public.order_belongs_to_user(uuid, uuid) to authenticated, service_role;

-- Se suma (AND) a «disputes: authenticated open» (opened_by = auth.uid()). Un pedido de invitado (user_id null) no es de nadie con sesión.
do $mig$
begin
  if not exists (select 1 from pg_policy where polrelid = 'public.disputes'::regclass and polname = 'l4 own order insert') then
    create policy "l4 own order insert" on public.disputes as restrictive for insert to authenticated
      with check (public.order_belongs_to_user(disputes.order_id, (select auth.uid())));
  end if;
end
$mig$;

-- Una disputa nace abierta y sin resolver: lo demás lo deciden el dueño (UPDATE status/resolution) o el servidor (stripe-refund con service_role).
-- Solo actúa con el rol de la API; service_role, funciones SECURITY DEFINER y migraciones no se tocan.
create or replace function public.disputes_client_insert_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.status := 'open';
    new.resolution := null;
    new.refund_id := null;
    new.amount_cents := null;
    new.escalated_at := null;
  end if;
  return new;
end;
$$;
revoke all on function public.disputes_client_insert_guard() from public, anon, authenticated;
grant execute on function public.disputes_client_insert_guard() to service_role;

create or replace trigger trg_disputes_client_insert_guard
  before insert on public.disputes
  for each row execute function public.disputes_client_insert_guard();

-- ─────────────────────────── 3. permisos sobrantes ───────────────────────────
-- security_logs: ninguna pantalla ni función sin sesión la lee (la web lo hace con sesión de admin; las funciones de borrado de cuenta usan service_role).
revoke all on public.security_logs from anon;
-- admin_roles: la web y las funciones solo la LEEN (alta y baja van por admin_grant_role / admin_revoke_role, 284). authenticated se queda solo con SELECT.
revoke all on public.admin_roles from authenticated;
grant select on public.admin_roles to authenticated;

-- ─────────────────────────── 4. proveedor de un artículo ───────────────────────────
-- Los permisos de menu_items son por columna y supplier_id nunca tuvo UPDATE (el INSERT sí). La política del dueño («menu_items: business owner manage»)
-- y la restrictiva «l1 same business update» (280: el proveedor debe ser del mismo negocio que el artículo) siguen filtrando el UPDATE.
grant update (supplier_id) on public.menu_items to authenticated;

-- ─────────────────────────── 5. nombre en el recibo (P05D-03) ───────────────────────────
-- employees solo concede UPDATE(status) y solo a la propia persona; el dueño cambia el nombre del recibo con esta función.
create or replace function public.owner_set_employee_receipt_name(p_employee_id uuid, p_name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := nullif(btrim(coalesce(p_name, '')), '');
begin
  if (select auth.uid()) is null then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if not exists (
    select 1
      from public.employees e
      join public.businesses b on b.id = e.business_id
     where e.id = p_employee_id and b.owner_id = (select auth.uid())
  ) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if v_name is not null then
    if char_length(v_name) > 40 then
      raise exception 'receipt_name_too_long' using errcode = '22023';
    end if;
    -- controles C0/C1, separadores de línea/párrafo, marcas de ancho cero y de dirección (bidi): no tienen sitio en un recibo impreso.
    if v_name ~ '[[:cntrl:]\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]' then
      raise exception 'receipt_name_invalid_chars' using errcode = '22023';
    end if;
  end if;
  update public.employees set receipt_display_name = v_name where id = p_employee_id;
  return v_name;
end;
$$;
revoke all on function public.owner_set_employee_receipt_name(uuid, text) from public, anon;
grant execute on function public.owner_set_employee_receipt_name(uuid, text) to authenticated, service_role;
