-- 291 — Galería «Personas en el local»: privacidad de nombre/mesa y mesa por persona (R-2b).
-- ESTADO: SIN APLICAR (la aplica Planning por MCP cuando Juan diga «aplica 291»; nunca `supabase db push`).
--
-- Aditiva, idempotente y sin tocar datos existentes.
--   1. venue_table_seats: «la última mesa cuyo QR escaneó la persona en este local». Sin permisos para anon ni authenticated: solo por funciones.
--   2. set_my_table(token) / clear_my_table(business): escribir y borrar esa fila.
--   3. room_present_people(room): la lista de personas del local con nombre y mesa SOLO si la persona lo permite
--      (users.privacy_settings: showNameInVenueGallery, ausente = true · showTableInVenueGallery, ausente = false). Quien llama ve siempre lo suyo.
--   4. room_present_users(room): misma firma y columnas que hoy (build 20); delega en la anterior y devuelve '' en nombre/usuario de quien lo ocultó.
-- Rollback: supabase/rollbacks/291_people_gallery_privacy_table_seat_rollback.sql · Borrado de lo nuevo: supabase/rollbacks/291_destructive.sql
-- Prueba local: supabase/scripts/291_check.sql y supabase/tests/15_people_gallery.sql

-- ═══════════════ 1 · tabla ═══════════════
create table if not exists public.venue_table_seats (
  user_id     uuid not null references public.users(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  table_id    uuid not null references public.tables(id) on delete cascade,
  set_at      timestamptz not null default now(),
  expires_at  timestamptz not null,
  constraint venue_table_seats_pkey primary key (user_id, business_id)
);
alter table public.venue_table_seats enable row level security;
revoke all on public.venue_table_seats from public, anon, authenticated;
comment on table public.venue_table_seats is
  'La última mesa cuyo QR escaneó cada persona en cada local (una fila por persona y local). Declarada por la persona, no verificable. Solo se toca por set_my_table / clear_my_table; se lee solo dentro de room_present_people y solo si la persona activó showTableInVenueGallery.';

-- ═══════════════ 2 · set_my_table / clear_my_table ═══════════════
create or replace function public.set_my_table(p_token text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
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
$$;

create or replace function public.clear_my_table(p_business uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.venue_table_seats where user_id = (select auth.uid()) and business_id = p_business;
$$;

-- ═══════════════ 3 · room_present_people ═══════════════
-- Mismos filtros y orden que room_present_users de la 289; la diferencia es solo qué columnas llegan para cada persona.
create or replace function public.room_present_people(p_room uuid)
returns table (id uuid, username text, display_name text, avatar_url text, table_label text)
language sql
stable
security definer
set search_path = ''
as $$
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
$$;
comment on function public.room_present_people(uuid) is
  'Present people of the venue of p_room, as room_present_users (289) plus table_label. username/display_name are NULL for others who turned off showNameInVenueGallery; table_label is NULL unless showTableInVenueGallery is true and the person has a live seat in this venue. The caller always sees their own.';

-- ═══════════════ 4 · room_present_users delega (clientes build 20) ═══════════════
create or replace function public.room_present_users(p_room uuid)
returns table (id uuid, username text, display_name text, avatar_url text)
language sql
stable
security definer
set search_path = ''
as $$
  select pp.id, coalesce(pp.username, ''), coalesce(pp.display_name, ''), pp.avatar_url
    from public.room_present_people(p_room) pp
$$;
comment on function public.room_present_users(uuid) is
  'Present people of the venue of p_room (compat for build 20): delegates to room_present_people; name and username are empty for people who hid their name.';

-- ═══════════════ 5 · permisos ═══════════════
revoke all on function public.set_my_table(text), public.clear_my_table(uuid), public.room_present_people(uuid), public.room_present_users(uuid) from public, anon;
grant execute on function public.set_my_table(text), public.clear_my_table(uuid), public.room_present_people(uuid), public.room_present_users(uuid) to authenticated;
