-- Rollback de 291: devuelve room_present_users a su cuerpo de la 289 (create or replace, sin DROP). No borra la tabla ni las funciones nuevas
-- (eso va aparte, en 291_destructive.sql, y solo si hace falta). Con esto el servidor se comporta como antes de la 291 para todos los clientes.
create or replace function public.room_present_users(p_room uuid)
returns table (id uuid, username text, display_name text, avatar_url text)
language sql stable security definer set search_path = ''
as $$
  select u.id, u.username, u.display_name, u.avatar_url
    from (
      select g.user_id, max(g.last_seen_at) as last_seen_at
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
       group by g.user_id
    ) p
    join public.users u on u.id = p.user_id
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
   order by (u.id = (select auth.uid())) desc, p.last_seen_at desc, u.id
   limit 200
$$;
comment on function public.room_present_users(uuid) is
  'Present people of the venue of p_room (room_geo_presence not expired in any room of the business, once each). Empty for anyone who cannot access p_room right now (can_access_room).';
