-- Rollback de 295: quita «Cambiar QR» de mesa y devuelve las dos funciones anteriores a su cuerpo de antes. No deshace códigos ya cambiados.
-- Si el panel nuevo sigue desplegado, su botón «Cambiar QR» de una mesa dará error hasta revertirlo también.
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
  loop
    v := public.gen_short_code(4);
    exit when not exists (select 1 from public.tables t where t.business_id = v_biz and t.short_code = v);
  end loop;
  update public.tables set short_code = v where id = p_table_id;
  return v;
end;
$$;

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

  return _new_token;
end;
$$;

drop function if exists public.regenerate_table_qr_token(uuid);
drop function if exists public.next_table_short_code(uuid);
