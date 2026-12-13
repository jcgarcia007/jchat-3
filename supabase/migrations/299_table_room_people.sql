-- 299 · Subchat de mesa: «En esta mesa» y «De paso» (E3).
--   1. venue_room_views: la sala que cada persona tiene abierta AHORA (una fila por persona). Sin permisos directos; solo por funciones.
--   2. touch_room_view(sala) / clear_room_view(): la app la renueva cada 60 s y la borra al salir. Una vista vale 3 minutos.
--      Las filas caducadas del local se borran en el propio latido (sin cron).
--   3. room_people_tables(sala): las columnas de room_present_people más `relation`.
--        sala de una mesa → 'anchored': presentes con asiento vigente en ESA mesa, cuya mesa se ve (regla de la 298), sin dueño ni personal;
--                           'visiting': quien tiene la sala abierta (y uno mismo) y no está en el grupo anterior.
--        otra sala        → todos los presentes del local con 'present', como hoy.
--      room_present_people NO se toca: la app sin actualizar sigue igual.
-- Necesita la 298 (table_is_visible). Rollback: supabase/rollbacks/299_table_room_people_rollback.sql
-- Comprobación: supabase/scripts/299_check.sql · Prueba local: supabase/scripts/test_299_local.sh

create table if not exists public.venue_room_views (
  user_id     uuid not null references public.users(id) on delete cascade,
  room_id     uuid not null references public.rooms(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  seen_at     timestamptz not null default now(),
  constraint venue_room_views_pkey primary key (user_id)
);
alter table public.venue_room_views enable row level security;
revoke all on public.venue_room_views from public, anon, authenticated;
create index if not exists idx_venue_room_views_business_seen on public.venue_room_views (business_id, seen_at);
comment on table public.venue_room_views is
  'La sala del local que cada persona tiene abierta ahora (una fila por persona, caduca a los 3 minutos sin latido). Solo por touch_room_view / clear_room_view; se lee dentro de room_people_tables.';

create or replace function public.touch_room_view(p_room uuid)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_biz uuid;
begin
  if v_uid is null then raise exception 'auth_required'; end if;
  if not public.can_access_room(p_room) then raise exception 'no_access'; end if;
  select r.business_id into v_biz from public.rooms r where r.id = p_room;
  delete from public.venue_room_views where business_id = v_biz and seen_at <= now() - interval '3 minutes';
  insert into public.venue_room_views (user_id, room_id, business_id, seen_at)
  values (v_uid, p_room, v_biz, now())
  on conflict on constraint venue_room_views_pkey
  do update set room_id = excluded.room_id, business_id = excluded.business_id, seen_at = excluded.seen_at;
end
$function$;
revoke all on function public.touch_room_view(uuid) from public, anon;
grant execute on function public.touch_room_view(uuid) to authenticated, service_role;

create or replace function public.clear_room_view()
 returns void
 language sql
 security definer
 set search_path to ''
as $function$
  delete from public.venue_room_views where user_id = (select auth.uid());
$function$;
revoke all on function public.clear_room_view() from public, anon;
grant execute on function public.clear_room_view() to authenticated, service_role;

create or replace function public.room_people_tables(p_room uuid)
 returns table(id uuid, username text, display_name text, avatar_url text, table_label text, relation text)
 language sql
 stable security definer
 set search_path to ''
as $function$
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
      join public.venue_room_views v on v.room_id = ctx.room_id and v.seen_at > now() - interval '3 minutes'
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
                    where v.user_id = p.user_id and v.room_id = p.room_id and v.seen_at > now() - interval '3 minutes') as viewing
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
revoke all on function public.room_people_tables(uuid) from public, anon;
grant execute on function public.room_people_tables(uuid) to authenticated, service_role;
