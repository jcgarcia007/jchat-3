-- 298 · «Mostrar mi mesa» encendido por defecto, solo para quien ya vio el aviso (E2).
--   1. table_is_visible(persona): la ÚNICA regla de «¿se ve su mesa?»:
--        tableVisibility = 'off' → no · 'on' → sí · sin elección y showTableInVenueGallery = true (app vieja) → sí
--        · sin elección y con tableDisclosureSeenAt (vio el aviso) → sí · en cualquier otro caso → no.
--      La app sin actualizar no escribe las claves nuevas, así que se comporta como antes.
--   2. my_table_visibility(): el estado propio (visible, elección, aviso visto). Sirve además para saber si el servidor tiene la 298.
--   3. update_my_settings admite tableVisibility ('on'|'off') y tableDisclosureSeenAt (true; la fecha la pone el servidor y no se mueve).
--   4. Guardia en users: una escritura directa de la app en settings no puede inventar, cambiar ni borrar tableDisclosureSeenAt,
--      ni borrar tableVisibility.
--      App vieja y nueva a la vez: la clave vieja showTableInVenueGallery refleja la elección (o el aviso visto), y cambiarla
--      desde la app vieja cuenta como elección. Así su interruptor nunca dice «apagado» con la mesa a la vista.
--   5. set_my_table: dueño y personal no quedan anclados.
--   6. room_present_people: misma firma y columnas; la mesa sigue la regla 1 y no se enseña la del personal.
-- Rollback: supabase/rollbacks/298_table_visibility_rollback.sql · Comprobación: supabase/scripts/298_check.sql
-- Prueba local: supabase/scripts/test_298_local.sh

create or replace function public.table_is_visible(p_user uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to ''
as $function$
  select coalesce((
    select case
             when u.settings ->> 'tableVisibility' = 'off' then false
             when u.settings ->> 'tableVisibility' = 'on' then true
             when u.privacy_settings ->> 'showTableInVenueGallery' = 'true' then true
             when u.settings ? 'tableDisclosureSeenAt' then true
             else false
           end
      from public.users u
     where u.id = p_user), false);
$function$;
revoke all on function public.table_is_visible(uuid) from public, anon, authenticated;
grant execute on function public.table_is_visible(uuid) to service_role;

create or replace function public.my_table_visibility()
 returns jsonb
 language sql
 stable security definer
 set search_path to ''
as $function$
  select jsonb_build_object(
           'visible', public.table_is_visible(u.id),
           'choice', case when u.settings ->> 'tableVisibility' in ('on', 'off') then u.settings ->> 'tableVisibility' end,
           'disclosed', coalesce(u.settings ? 'tableDisclosureSeenAt', false))
    from public.users u
   where u.id = (select auth.uid());
$function$;
revoke all on function public.my_table_visibility() from public, anon;
grant execute on function public.my_table_visibility() to authenticated, service_role;

CREATE OR REPLACE FUNCTION public.update_my_settings(p_patch jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_key text;
  v_val jsonb;
  v_hint_key text;
  v_hint_val jsonb;
  v_result jsonb;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then raise exception 'invalid_patch' using errcode = '22023'; end if;

  for v_key, v_val in select * from jsonb_each(p_patch) loop
    case v_key
      when 'notifWork', 'notifSocial', 'gamesEnabled', 'matchNotifyNewPeople' then
        if jsonb_typeof(v_val) <> 'boolean' then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'tableVisibility' then
        if jsonb_typeof(v_val) <> 'string' or (v_val #>> '{}') not in ('on','off') then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'tableDisclosureSeenAt' then
        -- el cliente solo dice «visto» (true); la fecha la pone el servidor, abajo
        if v_val is distinct from 'true'::jsonb then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'proximityMode' then
        if jsonb_typeof(v_val) <> 'string' or (v_val #>> '{}') not in ('all','favorites','visited','off') then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'appearance' then
        if jsonb_typeof(v_val) <> 'string' or (v_val #>> '{}') not in ('dark','light','system') then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'feedRadiusMiles' then
        if jsonb_typeof(v_val) <> 'number' or (v_val #>> '{}') not in ('5','10','25','50','100') then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'pushPreviewDm', 'pushPreviewMatch' then
        if jsonb_typeof(v_val) <> 'string' or (v_val #>> '{}') not in ('full','name','discreet') then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'matchAgeMin', 'matchAgeMax' then
        if jsonb_typeof(v_val) <> 'number' or (v_val #>> '{}')::numeric < 18 or (v_val #>> '{}')::numeric > 99 then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
      when 'hints' then
        if jsonb_typeof(v_val) <> 'object' then raise exception 'invalid_value_for_%', v_key using errcode = '22023'; end if;
        for v_hint_key, v_hint_val in select * from jsonb_each(v_val) loop
          if v_hint_key not in ('profileMenuSeen') then raise exception 'unknown_hint_%', v_hint_key using errcode = '22023'; end if;
          if jsonb_typeof(v_hint_val) <> 'boolean' then raise exception 'invalid_value_for_hints.%', v_hint_key using errcode = '22023'; end if;
        end loop;
      else
        raise exception 'unknown_setting_%', v_key using errcode = '22023';
    end case;
  end loop;

  update public.users u
     set settings = (coalesce(u.settings, '{}'::jsonb) || (p_patch - 'hints'))
                    || case when p_patch ? 'hints' then
                         jsonb_build_object('hints',
                           (case when jsonb_typeof(u.settings -> 'hints') = 'object' then u.settings -> 'hints' else '{}'::jsonb end)
                           || (p_patch -> 'hints'))
                       else '{}'::jsonb end
                    || case when p_patch ? 'tableDisclosureSeenAt' then
                         jsonb_build_object('tableDisclosureSeenAt', coalesce(u.settings -> 'tableDisclosureSeenAt', to_jsonb(now())))
                       else '{}'::jsonb end,
         -- la clave de la app vieja enseña lo que de verdad pasa: la elección, o «visible» al ver el aviso sin haber elegido
         privacy_settings = case
                              when p_patch ? 'tableVisibility' then
                                coalesce(u.privacy_settings, '{}'::jsonb) || jsonb_build_object('showTableInVenueGallery', p_patch ->> 'tableVisibility' = 'on')
                              when p_patch ? 'tableDisclosureSeenAt' and not coalesce(u.settings ? 'tableVisibility', false) then
                                coalesce(u.privacy_settings, '{}'::jsonb) || jsonb_build_object('showTableInVenueGallery', true)
                              else u.privacy_settings
                            end
   where u.id = v_uid
  returning u.settings into v_result;
  return coalesce(v_result, '{}'::jsonb);
end;
$function$;

-- no es SECURITY DEFINER a propósito: current_user dice si escribe la app (authenticated) o una función del servidor
create or replace function public.guard_table_settings()
 returns trigger
 language plpgsql
 set search_path to ''
as $function$
begin
  if current_user not in ('authenticated', 'anon') then return new; end if;
  if new.settings is null or jsonb_typeof(new.settings) <> 'object' then
    if tg_op = 'UPDATE' then new.settings := old.settings; else new.settings := '{}'::jsonb; end if;
  end if;
  new.settings := coalesce(new.settings, '{}'::jsonb) - 'tableDisclosureSeenAt';
  if tg_op = 'UPDATE' then
    if old.settings ? 'tableDisclosureSeenAt' then
      new.settings := new.settings || jsonb_build_object('tableDisclosureSeenAt', old.settings -> 'tableDisclosureSeenAt');
    end if;
    if old.settings ? 'tableVisibility' and not (new.settings ? 'tableVisibility') then
      new.settings := new.settings || jsonb_build_object('tableVisibility', old.settings -> 'tableVisibility');
    end if;
    -- el interruptor de la app vieja (guarda privacy_settings entero): solo un CAMBIO real cuenta como elección.
    -- true → false apaga; no-true → true enciende. Un false que aparece por primera vez es su valor por defecto y se ignora.
    if new.privacy_settings ->> 'showTableInVenueGallery' = 'false' and old.privacy_settings ->> 'showTableInVenueGallery' = 'true' then
      new.settings := new.settings || '{"tableVisibility":"off"}'::jsonb;
    elsif new.privacy_settings ->> 'showTableInVenueGallery' = 'true' and old.privacy_settings ->> 'showTableInVenueGallery' is distinct from 'true' then
      new.settings := new.settings || '{"tableVisibility":"on"}'::jsonb;
    end if;
  end if;
  return new;
end;
$function$;
revoke all on function public.guard_table_settings() from public, anon, authenticated;
create or replace trigger trg_users_table_settings_guard
  before insert or update of settings, privacy_settings on public.users
  for each row execute function public.guard_table_settings();

CREATE OR REPLACE FUNCTION public.set_my_table(p_token text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := (select auth.uid());
  v_tab   uuid;
  v_biz   uuid;
  v_label text;
  v_exp   timestamptz;
begin
  if v_uid is null then raise exception 'auth_required'; end if;
  select t.id, t.business_id, t.label into v_tab, v_biz, v_label
    from public.tables t
   where t.qr_token = btrim(coalesce(p_token, '')) and btrim(coalesce(p_token, '')) <> '' and t.is_active;
  if v_tab is null then raise exception 'invalid_qr'; end if;
  -- el dueño y el personal nunca quedan anclados a una mesa: se responde como un éxito (así la app no reintenta) sin escribir asiento
  if public.is_venue_staff(v_biz, v_uid) then
    delete from public.venue_table_seats where user_id = v_uid and business_id = v_biz;
    return v_label;
  end if;
  if not exists (
    select 1
      from public.room_geo_presence g
      join public.rooms r on r.id = g.room_id
     where g.user_id = v_uid and r.business_id = v_biz and g.expires_at > now()
  ) then
    raise exception 'not_present';
  end if;
  -- limpieza de lo caducado de esta persona (cualquier local)
  delete from public.venue_table_seats where user_id = v_uid and expires_at <= now();
  v_exp := least(public.venue_session_expires_at(v_biz), now() + interval '12 hours');
  insert into public.venue_table_seats (user_id, business_id, table_id, set_at, expires_at)
  values (v_uid, v_biz, v_tab, now(), v_exp)
  on conflict on constraint venue_table_seats_pkey
  do update set table_id = excluded.table_id, set_at = excluded.set_at, expires_at = excluded.expires_at;
  return v_label;
end
$function$;

CREATE OR REPLACE FUNCTION public.room_present_people(p_room uuid)
 RETURNS TABLE(id uuid, username text, display_name text, avatar_url text, table_label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select u.id,
         case when p.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.username end,
         case when p.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.display_name end,
         u.avatar_url,
         case when (p.me or public.table_is_visible(u.id)) and not public.is_venue_staff(p.business_id, u.id) then
           (select t.label
              from public.venue_table_seats s
              join public.tables t on t.id = s.table_id and t.is_active
             where s.user_id = u.id and s.business_id = p.business_id and s.expires_at > now())
         end
    from (
      select g.user_id, r.business_id, max(g.last_seen_at) as last_seen_at, (g.user_id = (select auth.uid())) as me
        from public.rooms r
        join public.rooms gr on gr.business_id = r.business_id
        join public.room_geo_presence g on g.room_id = gr.id
       where r.id = p_room
         and (select auth.uid()) is not null
         and public.can_access_room(p_room)
         and g.expires_at > now()
         and not public.is_blocked((select auth.uid()), g.user_id)
         and not exists (
               select 1 from public.bans x
                where x.user_id = g.user_id
                  and (x.business_id = r.business_id
                       or x.room_id in (select r2.id from public.rooms r2 where r2.business_id = r.business_id)))
         and (public.review_is_group_business(r.business_id) or not public.review_is_member(g.user_id))
       group by g.user_id, r.business_id
    ) p
    join public.users u on u.id = p.user_id
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
   order by p.me desc, p.last_seen_at desc, u.id
   limit 200
$function$;
