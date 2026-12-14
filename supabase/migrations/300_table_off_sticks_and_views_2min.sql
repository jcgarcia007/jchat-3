-- 300 · Dos ajustes de la 298/299:
--   1. Una mesa apagada no la vuelve a encender una escritura directa en users (app sin actualizar con Privacidad abierta).
--      Solo update_my_settings pasa de «off» a «on». Apagar desde la app vieja (true -> false) sigue valiendo.
--   2. «De paso» caduca a los 2 minutos (antes 3): con latido y consulta cada 60 s, nadie queda más de 3 minutos.
-- Necesita la 298 y la 299. No destructiva e idempotente. Rollback: supabase/rollbacks/300_table_off_sticks_and_views_2min_rollback.sql

CREATE OR REPLACE FUNCTION public.guard_table_settings()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
    -- 300: un «apagado» solo se deshace con update_my_settings (que no pasa por aquí). Una escritura directa —la app sin
    -- actualizar guarda privacy_settings entero, quizá con una copia antigua— ni enciende la mesa ni deja la clave en true.
    if old.settings ->> 'tableVisibility' = 'off' then
      new.settings := new.settings || '{"tableVisibility":"off"}'::jsonb;
      if new.privacy_settings ->> 'showTableInVenueGallery' = 'true' then
        new.privacy_settings := new.privacy_settings || '{"showTableInVenueGallery":false}'::jsonb;
      end if;
    end if;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.touch_room_view(p_room uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := (select auth.uid());
  v_biz uuid;
begin
  if v_uid is null then raise exception 'auth_required'; end if;
  if not public.can_access_room(p_room) then raise exception 'no_access'; end if;
  select r.business_id into v_biz from public.rooms r where r.id = p_room;
  delete from public.venue_room_views where business_id = v_biz and seen_at <= now() - interval '2 minutes';
  insert into public.venue_room_views (user_id, room_id, business_id, seen_at)
  values (v_uid, p_room, v_biz, now())
  on conflict on constraint venue_room_views_pkey
  do update set room_id = excluded.room_id, business_id = excluded.business_id, seen_at = excluded.seen_at;
end
$function$;

CREATE OR REPLACE FUNCTION public.room_people_tables(p_room uuid)
 RETURNS TABLE(id uuid, username text, display_name text, avatar_url text, table_label text, relation text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with ctx as (
    select r.id as room_id, r.business_id, (select auth.uid()) as me,
           exists (select 1 from public.tables t where t.room_id = r.id and t.business_id = r.business_id and t.is_active) as is_table
      from public.rooms r
     where r.id = p_room
       and (select auth.uid()) is not null
       and public.can_access_room(p_room)
  ),
  candidates as (
    -- presentes en el local (como room_present_people)
    select g.user_id, g.last_seen_at
      from ctx
      join public.rooms gr on gr.business_id = ctx.business_id
      join public.room_geo_presence g on g.room_id = gr.id
     where g.expires_at > now()
    union all
    -- en el subchat de una mesa: el dueño y el personal que lo tienen abierto (el dueño no tiene presencia)
    select v.user_id, v.seen_at
      from ctx
      join public.venue_room_views v on v.room_id = ctx.room_id and v.seen_at > now() - interval '2 minutes'
     where ctx.is_table and public.is_venue_staff(ctx.business_id, v.user_id)
    union all
    -- y quien pregunta, que se ve siempre a sí mismo
    select ctx.me, now() from ctx where ctx.is_table
  ),
  people as (
    select c.user_id, max(c.last_seen_at) as last_seen_at, ctx.business_id, ctx.room_id, ctx.is_table, (c.user_id = ctx.me) as me
      from candidates c, ctx
     where not public.is_blocked(ctx.me, c.user_id)
       and not exists (
             select 1 from public.bans x
              where x.user_id = c.user_id
                and (x.business_id = ctx.business_id
                     or x.room_id in (select r2.id from public.rooms r2 where r2.business_id = ctx.business_id)))
       and (public.review_is_group_business(ctx.business_id) or not public.review_is_member(c.user_id))
     group by c.user_id, ctx.business_id, ctx.room_id, ctx.is_table, ctx.me
  ),
  flagged as (
    select p.*,
           p.is_table
             and not public.is_venue_staff(p.business_id, p.user_id)
             and public.table_is_visible(p.user_id)
             and exists (select 1 from public.venue_table_seats s
                           join public.tables t on t.id = s.table_id and t.is_active
                          where s.user_id = p.user_id and s.business_id = p.business_id and s.expires_at > now()
                            and t.room_id = p.room_id) as anchored,
           exists (select 1 from public.venue_room_views v
                    where v.user_id = p.user_id and v.room_id = p.room_id and v.seen_at > now() - interval '2 minutes') as viewing
      from people p
  )
  select u.id,
         case when f.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.username end,
         case when f.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.display_name end,
         u.avatar_url,
         case when (f.me or public.table_is_visible(u.id)) and not public.is_venue_staff(f.business_id, u.id) then
           (select t.label
              from public.venue_table_seats s
              join public.tables t on t.id = s.table_id and t.is_active
             where s.user_id = u.id and s.business_id = f.business_id and s.expires_at > now())
         end,
         case when not f.is_table then 'present' when f.anchored then 'anchored' else 'visiting' end
    from flagged f
    join public.users u on u.id = f.user_id
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
     and (not f.is_table or f.anchored or f.viewing or f.me)
   order by f.me desc, f.anchored desc, f.last_seen_at desc, u.id
   limit 200
$function$;
