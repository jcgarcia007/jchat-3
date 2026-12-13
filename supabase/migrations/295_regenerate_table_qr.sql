-- 295: «Cambiar QR» de una mesa (panel web, C1).
-- Antes: tables.qr_token no se podía cambiar (sin permiso de UPDATE ni función). regenerate_table_code solo cambia el código corto de la dirección legible.
-- Qué (no destructivo; create or replace, idempotente):
--   · next_table_short_code(uuid)       NUEVA, interna: la regla del código corto (4 caracteres, único en el local). La usan las dos de abajo.
--   · regenerate_table_code(uuid)       misma firma, permisos y comportamiento; ahora usa el ayudante.
--   · regenerate_table_qr_token(uuid)   NUEVA: en una transacción cambia tables.qr_token, tables.short_code y, si la mesa tiene subchat, rooms.qr_token
--     de su sala; quita los asientos (venue_table_seats) puestos con el código viejo y deja una fila en security_logs (sin códigos).
--     Solo el dueño del local o un admin de plataforma. Devuelve {qr_token, short_code}; nunca el token de la sala.
--   · regenerate_room_qr_token(uuid)    misma firma, permisos y resultado; ahora deja también una fila en security_logs.
-- Pendiente (no se toca aquí): resolve_table_qr no aplica business_visible_to (262).
-- Rollback: supabase/rollbacks/295_regenerate_table_qr_rollback.sql · Comprobación: supabase/scripts/295_check.sql · Prueba local: supabase/scripts/test_295_local.sh

create or replace function public.next_table_short_code(p_business_id uuid)
returns text
language plpgsql security invoker set search_path = ''
as $$
declare v text;
begin
  loop
    v := public.gen_short_code(4);
    exit when not exists (select 1 from public.tables t where t.business_id = p_business_id and t.short_code = v);
  end loop;
  return v;
end;
$$;
revoke all on function public.next_table_short_code(uuid) from public, anon, authenticated;

create or replace function public.regenerate_table_code(p_table_id uuid)
returns text
language plpgsql security definer set search_path = 'public'
as $$
declare v_biz uuid; v text;
begin
  select business_id into v_biz from public.tables where id = p_table_id;
  if v_biz is null or not exists (select 1 from public.businesses b where b.id = v_biz and b.owner_id = auth.uid()) then
    raise exception 'not_owner' using errcode = '42501';
  end if;
  v := public.next_table_short_code(v_biz);
  update public.tables set short_code = v where id = p_table_id;
  return v;
end;
$$;

create or replace function public.regenerate_table_qr_token(p_table_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_biz uuid;
  v_room uuid;
  v_active boolean;
  v_token text;
  v_code text;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  select t.business_id, t.room_id, t.is_active into v_biz, v_room, v_active
    from public.tables t where t.id = p_table_id for update;
  if v_biz is null then raise exception 'table_not_found' using errcode = 'P0002'; end if;
  if not (public.owns_business_of_table(p_table_id) or public.is_platform_admin()) then
    raise exception 'not_owner' using errcode = '42501';
  end if;
  if not coalesce(v_active, false) then raise exception 'table_inactive' using errcode = '22023'; end if;

  v_token := public.generate_table_qr_token(v_biz);
  v_code := public.next_table_short_code(v_biz);
  update public.tables set qr_token = v_token, short_code = v_code where id = p_table_id;

  if v_room is not null then
    update public.rooms r set qr_token = public.generate_room_qr_token(v_biz, r.parent_room_id is not null)
     where r.id = v_room and r.business_id = v_biz;
  end if;

  delete from public.venue_table_seats s where s.table_id = p_table_id;

  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'table_qr_regenerated', 'table', p_table_id, 'business=' || v_biz);

  return jsonb_build_object('qr_token', v_token, 'short_code', v_code);
end;
$$;
revoke all on function public.regenerate_table_qr_token(uuid) from public, anon;
grant execute on function public.regenerate_table_qr_token(uuid) to authenticated;

create or replace function public.regenerate_room_qr_token(_room_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  _business_id    uuid;
  _parent_room_id uuid;
  _owner_id       uuid;
  _new_token      text;
begin
  if auth.uid() is null then
    raise exception 'auth_required';
  end if;

  select r.business_id, r.parent_room_id
  into   _business_id, _parent_room_id
  from   public.rooms r
  where  r.id = _room_id;

  if _business_id is null then
    raise exception 'room_not_found';
  end if;

  select b.owner_id into _owner_id from public.businesses b where b.id = _business_id;

  if _owner_id is distinct from auth.uid() then
    raise exception 'not_authorized';
  end if;

  _new_token := public.generate_room_qr_token(_business_id, _parent_room_id is not null);

  update public.rooms set qr_token = _new_token where id = _room_id;

  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'room_qr_regenerated', 'room', _room_id, 'business=' || _business_id);

  return _new_token;
end;
$$;
