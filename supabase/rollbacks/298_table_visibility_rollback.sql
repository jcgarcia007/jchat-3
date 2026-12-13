-- Rollback de la 298: vuelven update_my_settings, set_my_table y room_present_people de antes y se quitan la guardia y las funciones nuevas.
-- Las claves tableVisibility / tableDisclosureSeenAt que ya estén en users.settings se quedan (nadie las lee).
-- ANTES de ejecutar esto, ejecutar el rollback de la 299 si está aplicada (usa table_is_visible).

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
   where u.id = v_uid
  returning u.settings into v_result;
  return coalesce(v_result, '{}'::jsonb);
end;
$function$;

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
         case when p.me or coalesce(u.privacy_settings->>'showTableInVenueGallery', 'false') = 'true' then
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

drop trigger if exists trg_users_table_settings_guard on public.users;
drop function if exists public.guard_table_settings();
drop function if exists public.my_table_visibility();
drop function if exists public.table_is_visible(uuid);
