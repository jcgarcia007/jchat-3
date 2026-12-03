-- 280 · Seguridad L1-1: un negocio no escribe sobre lo de otro + tope del radio de geovalla
-- ESTADO: NO APLICADA. La aplica Planning por MCP cuando Juan diga «aplica 280».
-- Hallazgos: P09-01, P09-02, P03D-01 (parte A) · P05C-02, P09-03 (parte B).
-- No destructiva y re-ejecutable: sin drop/delete/truncate, no cambia ningún dato ni el radio de ningún local.
--
-- Mecanismo (parte A): políticas AS RESTRICTIVE para authenticated, solo INSERT y UPDATE (WITH CHECK). Se suman (AND) a las políticas
-- existentes sin reescribirlas y se quitan una a una. No afectan a service_role (bypassrls) ni a las funciones SECURITY DEFINER (corren
-- como dueño de las tablas). Una política de UPDATE sin USING no cambia qué filas se ven ni se borran.

-- ─────────────────────────── helpers ───────────────────────────
-- SECURITY DEFINER porque (a) una política de rooms que lea rooms recursa y (b) el cliente no ve salas inactivas ni todos los mensajes.
-- Solo responden sí/no sobre la pertenencia de ids que el llamante ya conoce.
create or replace function public.room_belongs_to_business(p_room uuid, p_business uuid) returns boolean
  language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.rooms r where r.id = p_room and r.business_id = p_business);
$$;

-- custom_roles «read» consulta employees: una política de employees que lea custom_roles recursa.
create or replace function public.custom_role_belongs_to_business(p_role uuid, p_business uuid) returns boolean
  language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.custom_roles cr where cr.id = p_role and cr.business_id = p_business);
$$;

create or replace function public.message_pinnable_in_room(p_message uuid, p_room uuid) returns boolean
  language sql stable security definer set search_path = '' as $$
  -- El mismo mensaje se puede fijar en varias salas del MISMO local (PinMessageSheet), así que se compara el local, no la sala.
  select exists (
    select 1 from public.messages m
      join public.rooms mr on mr.id = m.room_id
      join public.rooms pr on pr.business_id = mr.business_id
     where m.id = p_message and pr.id = p_room);
$$;

revoke all on function public.room_belongs_to_business(uuid, uuid) from public, anon;
revoke all on function public.message_pinnable_in_room(uuid, uuid) from public, anon;
revoke all on function public.custom_role_belongs_to_business(uuid, uuid) from public, anon;
grant execute on function public.custom_role_belongs_to_business(uuid, uuid) to authenticated, service_role;
grant execute on function public.room_belongs_to_business(uuid, uuid) to authenticated, service_role;
grant execute on function public.message_pinnable_in_room(uuid, uuid) to authenticated, service_role;

-- ─────────────────────────── parte A: políticas restrictivas ───────────────────────────
do $mig$
declare
  r record;
begin
  for r in
    select * from (values
      ('menu_item_photos', $c$
        exists (select 1 from public.menu_items i where i.id = menu_item_photos.menu_item_id and i.business_id = menu_item_photos.business_id)
      $c$),
      ('stock_by_location', $c$
        exists (select 1 from public.menu_items i where i.id = stock_by_location.menu_item_id and i.business_id = stock_by_location.business_id)
        and exists (select 1 from public.inventory_locations l where l.id = stock_by_location.location_id and l.business_id = stock_by_location.business_id)
      $c$),
      ('stock_movements', $c$
        exists (select 1 from public.menu_items i where i.id = stock_movements.menu_item_id and i.business_id = stock_movements.business_id)
      $c$),
      ('menu_item_costs', $c$
        exists (select 1 from public.menu_items i where i.id = menu_item_costs.menu_item_id and i.business_id = menu_item_costs.business_id)
      $c$),
      ('menu_items', $c$
        exists (select 1 from public.menu_categories c where c.id = menu_items.category_id and c.business_id = menu_items.business_id)
        and (menu_items.supplier_id is null
             or exists (select 1 from public.suppliers s where s.id = menu_items.supplier_id and s.business_id = menu_items.business_id))
      $c$),
      ('menu_item_modifier_groups', $c$
        exists (select 1 from public.menu_items i join public.modifier_groups g on g.business_id = i.business_id
                 where i.id = menu_item_modifier_groups.menu_item_id and g.id = menu_item_modifier_groups.modifier_group_id)
      $c$),
      -- table_waiters.business_id lo pone el disparador trg_table_waiters_business_id (desde la mesa) antes de evaluar la política.
      ('table_waiters', $c$
        public.is_platform_admin()
        or exists (select 1 from public.employees e where e.id = table_waiters.employee_id and e.business_id = table_waiters.business_id)
      $c$),
      ('employees', $c$
        employees.custom_role_id is null
        or public.custom_role_belongs_to_business(employees.custom_role_id, employees.business_id)
      $c$),
      ('offers', $c$
        offers.room_id is null or public.room_belongs_to_business(offers.room_id, offers.business_id)
      $c$),
      ('rooms', $c$
        rooms.parent_room_id is null or public.room_belongs_to_business(rooms.parent_room_id, rooms.business_id)
      $c$),
      -- bans: la política existente acepta «mi sala O mi local»; con los dos puestos deben ser del mismo local y mío.
      ('bans', $c$
        (bans.business_id is null or public.owns_business(bans.business_id))
        and (bans.room_id is null
             or (bans.business_id is null and public.owns_room_business(bans.room_id))
             or public.room_belongs_to_business(bans.room_id, bans.business_id))
      $c$),
      ('moderation_logs', $c$
        (moderation_logs.business_id is null or public.owns_business(moderation_logs.business_id))
        and (moderation_logs.room_id is null
             or (moderation_logs.business_id is null and public.owns_room_business(moderation_logs.room_id))
             or public.room_belongs_to_business(moderation_logs.room_id, moderation_logs.business_id))
      $c$),
      ('pinned_messages', $c$
        public.message_pinnable_in_room(pinned_messages.message_id, pinned_messages.room_id)
      $c$),
      -- parte B (P09-03): una solicitud de radio nace pendiente; solo un admin la resuelve (política «rir admin update»).
      ('radius_increase_requests', $c$
        radius_increase_requests.status = 'pending'
        and radius_increase_requests.reviewed_by is null
        and radius_increase_requests.reviewed_at is null
      $c$)
    ) as t(tbl, cond)
  loop
    if not exists (select 1 from pg_policy where polrelid = ('public.' || r.tbl)::regclass and polname = 'l1 same business insert') then
      execute format('create policy "l1 same business insert" on public.%I as restrictive for insert to authenticated with check (%s)', r.tbl, r.cond);
    end if;
    -- radius_increase_requests: el UPDATE es solo de admin (política existente); no se restringe.
    if r.tbl <> 'radius_increase_requests'
       and not exists (select 1 from pg_policy where polrelid = ('public.' || r.tbl)::regclass and polname = 'l1 same business update') then
      execute format('create policy "l1 same business update" on public.%I as restrictive for update to authenticated with check (%s)', r.tbl, r.cond);
    end if;
  end loop;
end
$mig$;

-- ─────────────────────────── parte A: funciones de inventario (P03D-01) ───────────────────────────
create or replace function public.inventory_set_location_qty(p_business_id uuid, p_menu_item_id uuid, p_location_id uuid, p_qty integer, p_reason text default 'count'::text)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_old integer; v_delta integer;
begin
  if not public.inv_can_manage(p_business_id) then raise exception 'forbidden' using errcode='42501'; end if;
  if not exists (select 1 from public.menu_items where id = p_menu_item_id and business_id = p_business_id)
     or not exists (select 1 from public.inventory_locations where id = p_location_id and business_id = p_business_id) then
    raise exception 'forbidden' using errcode='42501';
  end if;
  if p_qty < 0 then raise exception 'qty must be >= 0'; end if;

  select qty into v_old from public.stock_by_location
   where menu_item_id = p_menu_item_id and location_id = p_location_id;

  if v_old is null then
    insert into public.stock_by_location (business_id, menu_item_id, location_id, qty)
    values (p_business_id, p_menu_item_id, p_location_id, p_qty);
    v_delta := p_qty;
  else
    update public.stock_by_location set qty = p_qty, updated_at = now()
     where menu_item_id = p_menu_item_id and location_id = p_location_id;
    v_delta := p_qty - v_old;
  end if;

  if v_delta <> 0 then
    insert into public.stock_movements (menu_item_id, business_id, delta, reason, created_by)
    values (p_menu_item_id, p_business_id, v_delta, 'count_adj:'||coalesce(p_reason,'count'), auth.uid());
  end if;
end;
$$;

create or replace function public.inventory_transfer(p_business_id uuid, p_menu_item_id uuid, p_from_location uuid, p_to_location uuid, p_qty integer)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_from integer;
begin
  if not public.inv_can_manage(p_business_id) then raise exception 'forbidden' using errcode='42501'; end if;
  if not exists (select 1 from public.menu_items where id = p_menu_item_id and business_id = p_business_id)
     or not exists (select 1 from public.inventory_locations where id = p_from_location and business_id = p_business_id)
     or not exists (select 1 from public.inventory_locations where id = p_to_location and business_id = p_business_id) then
    raise exception 'forbidden' using errcode='42501';
  end if;
  if p_qty <= 0 then raise exception 'qty must be > 0'; end if;
  if p_from_location = p_to_location then raise exception 'from and to must differ'; end if;

  select qty into v_from from public.stock_by_location
   where menu_item_id = p_menu_item_id and location_id = p_from_location;
  if v_from is null or v_from < p_qty then raise exception 'insufficient stock at source'; end if;

  update public.stock_by_location set qty = qty - p_qty, updated_at = now()
   where menu_item_id = p_menu_item_id and location_id = p_from_location;

  insert into public.stock_by_location (business_id, menu_item_id, location_id, qty)
  values (p_business_id, p_menu_item_id, p_to_location, p_qty)
  on conflict (menu_item_id, location_id)
  do update set qty = public.stock_by_location.qty + excluded.qty, updated_at = now();

  insert into public.stock_movements (menu_item_id, business_id, delta, reason, created_by)
  values (p_menu_item_id, p_business_id, -p_qty, 'transfer_out', auth.uid()),
         (p_menu_item_id, p_business_id,  p_qty, 'transfer_in',  auth.uid());
end;
$$;

-- Defensa en profundidad: la suma solo cuenta filas del mismo local que el artículo.
create or replace function public.sbl_sync_total() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare
  v_item uuid;
  v_total integer;
begin
  v_item := coalesce(new.menu_item_id, old.menu_item_id);
  select coalesce(sum(s.qty), 0) into v_total
    from public.stock_by_location s
    join public.menu_items i on i.id = s.menu_item_id and i.business_id = s.business_id
   where s.menu_item_id = v_item;
  update public.menu_items set stock_count = v_total where id = v_item;
  return null;
end;
$$;

-- ─────────────────────────── parte B: tope del radio (P05C-02) ───────────────────────────
create or replace function public.enforce_business_radius_cap() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare
  cap       integer;
  eff       integer;
begin
  select coalesce(business_radius_max_m, 50) into cap from public.platform_config where id = true;
  cap := coalesce(cap, 50);

  -- Radio efectivo: es el que dejará trg_sync_business_coords_radius (que corre después de este disparador).
  eff := coalesce(new.geofence_radius_m, new.radius_m);

  if eff is not null and eff <= cap then
    return new;
  end if;

  -- Guardar sin aumentar el radio que el local ya tiene sigue permitido (no cambia ni bloquea ningún local existente).
  if tg_op = 'UPDATE' and eff is not null and eff <= coalesce(old.geofence_radius_m, old.radius_m) then
    return new;
  end if;

  if public.is_platform_admin() then
    return new;
  end if;

  if eff is not null and exists (
    select 1
      from public.radius_increase_requests r
      join public.admin_roles a on a.user_id = r.reviewed_by
     where r.business_id = new.id
       and r.status = 'approved'
       and r.requested_radius_m >= eff
  ) then
    return new;
  end if;

  raise exception 'geofence_radius_m % exceeds the % m cap without an approved radius increase request', eff, cap
    using errcode = 'check_violation';
end;
$$;

create or replace trigger trg_enforce_business_radius_cap
  before insert or update of geofence_radius_m, radius_m on public.businesses
  for each row execute function public.enforce_business_radius_cap();

-- ─────────────────────────── ROLLBACK (comentado; destructivo: lo ejecuta Juan en el SQL Editor) ───────────────────────────
-- do $$ declare t text; begin
--   foreach t in array array['menu_item_photos','stock_by_location','stock_movements','menu_item_costs','menu_items','menu_item_modifier_groups',
--                            'table_waiters','employees','offers','rooms','bans','moderation_logs','pinned_messages','radius_increase_requests'] loop
--     execute format('drop policy if exists "l1 same business insert" on public.%I', t);
--     execute format('drop policy if exists "l1 same business update" on public.%I', t);
--   end loop;
-- end $$;
-- drop function if exists public.room_belongs_to_business(uuid, uuid);
-- drop function if exists public.message_pinnable_in_room(uuid, uuid);
-- drop function if exists public.custom_role_belongs_to_business(uuid, uuid);
-- Las cuatro funciones y el disparador vuelven a su estado de 245: archivo completo en
-- supabase/rollbacks/280_security_l1_cross_business_radius_rollback.sql (probado por supabase/scripts/test_280_local.sh).
