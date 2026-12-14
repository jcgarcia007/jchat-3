-- 301 · Nombre por local: cada persona elige en cada local cómo se la ve (nombre del perfil, @usuario o un apodo), y se recuerda.
--   · El apodo es presentación, no anonimato: quien abra el perfil ve el @, y el dueño y el personal lo ven junto al apodo.
--   · Una sola función decide el nombre a mostrar (venue_shown); la usan las listas de presentes, Match, regalos, reportes y push.
--   · La app publicada sigue funcionando: mismas firmas y columnas en lo que ya existía.
-- Necesita 298, 299 y 300. No destructiva e idempotente. Rollback: supabase/rollbacks/301_venue_identities_rollback.sql

create table if not exists public.venue_identities (
  user_id uuid not null references public.users(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  mode text not null check (mode in ('name', 'username', 'nickname')),
  nickname text check (nickname is null or char_length(nickname) <= 20),
  -- false = al entrar, otra persona presente ya lo usaba: se ve con su nombre hasta que elija otro
  nickname_active boolean not null default true,
  nickname_changed_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (user_id, business_id)
);
create index if not exists venue_identities_business_idx on public.venue_identities (business_id) where mode = 'nickname';
alter table public.venue_identities enable row level security;
revoke all on table public.venue_identities from public, anon, authenticated;

-- Clave de comparación: sin mayúsculas, acentos, separadores ni invisibles, con las letras cirílicas/griegas que imitan a las latinas.
create or replace function public.venue_nick_key(p_text text)
 returns text language sql immutable set search_path to '' as $function$
  select coalesce(nullif(translate(
           regexp_replace(
             lower(regexp_replace(normalize(coalesce(p_text, ''), NFKD), '[\u0300-\u036f]', '', 'g')),
             '[\s._\-*|/\\,:;''"!¡?¿()\[\]{}·\u2022~`^+=<>#&%\u00a0\u00ad\u034f\u115f\u1160\u180e\u2000-\u2015\u2028-\u202f\u2060-\u206f\u2800\u3000\u3164\ufe00-\ufe0f\ufeff\uffa0\u17b4\u17b5\u180b-\u180f\U000E0000-\U000E0FFF]', '', 'g'),
           'аеорсхуіѕмткнвјԁαοικρτχνυε', 'aeopcxyismtkhbjdaoikptxvue'), ''), lower(coalesce(p_text, '')))
$function$;

-- «Presente» en el local: geopresencia vigente, o (dueño y personal) con una sala del local abierta ahora.
create or replace function public.venue_is_present(p_business uuid, p_user uuid)
 returns boolean language sql stable security definer set search_path to '' as $function$
  select exists (select 1 from public.room_geo_presence g join public.rooms r on r.id = g.room_id
                  where g.user_id = p_user and r.business_id = p_business and g.expires_at > now())
      or exists (select 1 from public.venue_room_views v
                  where v.user_id = p_user and v.business_id = p_business and v.seen_at > now() - interval '2 minutes')
$function$;

-- El nombre a mostrar de p_user en el local p_business, visto por p_viewer (null = nadie en particular).
-- legacy_hidden: apagó «Mostrar mi nombre» (ajuste antiguo) y todavía no ha elegido aquí; las listas lo dejan sin nombre.
create or replace function public.venue_shown(p_business uuid, p_user uuid, p_viewer uuid)
 returns table (display_name text, username text, mode text, legacy_hidden boolean)
 language sql stable security definer set search_path to '' as $function$
  select case when i.mode = 'nickname' and i.nickname_active then i.nickname
              when i.mode = 'username' then '@' || u.username
              else u.display_name end,
         case when i.mode = 'nickname' and i.nickname_active
                   and p_viewer is distinct from p_user
                   and not coalesce(public.is_venue_staff(p_business, p_viewer), false)
                   and not coalesce(p_viewer = (select auth.uid()) and public.is_platform_admin(), false)
              then null else u.username end,
         case when i.mode = 'nickname' and i.nickname_active then 'nickname' when i.mode = 'username' then 'username' else 'name' end,
         i.user_id is null and coalesce(u.privacy_settings ->> 'showNameInVenueGallery', 'true') = 'false'
    from public.users u
    left join public.venue_identities i on i.user_id = u.id and i.business_id = p_business
   where u.id = p_user
$function$;

create or replace function public.my_venue_identity(p_business uuid)
 returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare v_uid uuid := (select auth.uid()); v jsonb;
begin
  if v_uid is null then raise exception 'auth_required' using errcode = '28000'; end if;
  select jsonb_build_object(
           'mode', coalesce(i.mode, 'name'), 'nickname', i.nickname,
           'display_name', case when not s.legacy_hidden then s.display_name end,
           'username', s.username, 'chosen', i.user_id is not null, 'legacy_hidden', s.legacy_hidden,
           'clash', coalesce(i.mode = 'nickname' and not i.nickname_active, false),
           'minutes_left', case when i.nickname_active and i.nickname_changed_at > now() - interval '10 minutes'
                                then ceil(extract(epoch from (i.nickname_changed_at + interval '10 minutes' - now())) / 60)::int else 0 end)
    into v
    from public.venue_shown(p_business, v_uid, v_uid) s
    left join public.venue_identities i on i.user_id = v_uid and i.business_id = p_business;
  return v;
end
$function$;

-- Guarda la elección. Aquí están TODAS las validaciones del apodo: la app no es la barrera.
-- No exige estar presente (se elige en la hoja, antes de entrar); la unicidad se vuelve a comprobar al entrar.
create or replace function public.set_venue_identity(p_business uuid, p_mode text, p_nickname text default null)
 returns jsonb language plpgsql security definer set search_path to '' as $function$
declare
  v_uid uuid := (select auth.uid());
  v_old public.venue_identities%rowtype;
  v_venue text;
  v_nick text;
  v_key text;
  v_names text[];
  v_changed boolean := false;
begin
  if v_uid is null then raise exception 'auth_required' using errcode = '28000'; end if;
  if p_mode is null or p_mode not in ('name', 'username', 'nickname') then raise exception 'invalid_mode' using errcode = '22023'; end if;
  select b.name into v_venue from public.businesses b where b.id = p_business;
  if v_venue is null then raise exception 'not_found' using errcode = 'P0002'; end if;

  -- una sola decisión a la vez por local: guardar y entrar usan el mismo candado
  perform pg_advisory_xact_lock(hashtextextended('venue_identity:' || p_business::text, 0));
  select * into v_old from public.venue_identities i where i.user_id = v_uid and i.business_id = p_business;

  if p_mode = 'nickname' then
    v_nick := coalesce(p_nickname, v_old.nickname, '');
    -- saltos de línea, controles y marcas que invierten el texto
    if v_nick ~ '[\u0001-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]' then raise exception 'nickname_not_allowed' using errcode = '22023'; end if;
    v_nick := regexp_replace(v_nick, '[\u00ad\u17b4\u17b5\u180b-\u180f\u200b\u200c\u200e\u200f\u2060-\u2064\ufeff\U000E0000-\U000E0FFF]', '', 'g');
    v_nick := btrim(regexp_replace(v_nick, '[\s\u00a0\u2000-\u200a\u202f\u205f\u3000]+', ' ', 'g'));
    if regexp_replace(v_nick, '[\s\u034f\u115f\u1160\u200d\u2800\u3164\ufe00-\ufe0f\uffa0]', '', 'g') = '' then raise exception 'nickname_empty' using errcode = '22023'; end if;
    v_key := regexp_replace(public.venue_nick_key(v_nick), '[^a-z0-9]', '', 'g');
    -- el nombre del local, también sin su artículo («La Cantina» -> «cantina»)
    v_names := array[
      regexp_replace(public.venue_nick_key(v_venue), '[^a-z0-9]', '', 'g'),
      regexp_replace(public.venue_nick_key(regexp_replace(v_venue, '^\s*(el|la|los|las|the)\s+', '', 'i')), '[^a-z0-9]', '', 'g')];
    if char_length(v_nick) > 20
       or position('@' in normalize(v_nick, NFKC)) > 0
       or v_key ~ '(admin|staff|jchat|soporte|support|moderador|moderator|dueno|owner)'
       or translate(v_key, '013457', 'oieast') ~ '(admin|staff|jchat|soporte|support|moderador|moderator|dueno|owner)'
       or (char_length(v_names[1]) >= 2 and position(v_names[1] in v_key) > 0)
       or (char_length(v_names[2]) >= 4 and position(v_names[2] in v_key) > 0)
       or public.message_is_objectionable(v_nick)
    then raise exception 'nickname_not_allowed' using errcode = '22023'; end if;

    v_changed := v_old.nickname is distinct from v_nick;
    -- un cambio cada 10 minutos; con un choque pendiente se puede cambiar ya
    if v_changed and v_old.nickname is not null and v_old.nickname_active and v_old.nickname_changed_at > now() - interval '10 minutes' then
      raise exception 'nickname_too_soon' using errcode = '22023',
        detail = ceil(extract(epoch from (v_old.nickname_changed_at + interval '10 minutes' - now())) / 60)::int::text;
    end if;
    if exists (select 1 from public.venue_identities o
                where o.business_id = p_business and o.user_id <> v_uid and o.mode = 'nickname' and o.nickname_active
                  and public.venue_nick_key(o.nickname) = public.venue_nick_key(v_nick)
                  and (public.venue_is_present(p_business, o.user_id) or public.is_venue_staff(p_business, o.user_id))) then
      raise exception 'nickname_taken' using errcode = '23505';
    end if;
  end if;

  insert into public.venue_identities as i (user_id, business_id, mode, nickname, nickname_active, nickname_changed_at, updated_at)
  values (v_uid, p_business, p_mode, v_nick, true, case when p_mode = 'nickname' then now() end, now())
  on conflict (user_id, business_id) do update set
    mode = excluded.mode,
    nickname = coalesce(excluded.nickname, i.nickname),
    nickname_active = case when excluded.mode = 'nickname' then true else i.nickname_active end,
    nickname_changed_at = case when v_changed then now() else i.nickname_changed_at end,
    updated_at = now();
  return public.my_venue_identity(p_business);
end
$function$;

-- Al ENTRAR al local (no al renovar la presencia), el apodo guardado se compara con los de quienes ya están.
create or replace function public.venue_identity_on_entry()
 returns trigger language plpgsql security definer set search_path to '' as $function$
declare v_business uuid; v_nick text;
begin
  if new.expires_at <= now() then return new; end if;
  if tg_op = 'UPDATE' then
    if old.expires_at > now() then return new; end if;
  end if;
  select r.business_id into v_business from public.rooms r where r.id = new.room_id;
  select i.nickname into v_nick from public.venue_identities i where i.user_id = new.user_id and i.business_id = v_business and i.mode = 'nickname';
  if v_nick is null then return new; end if;
  if exists (select 1 from public.room_geo_presence g join public.rooms r on r.id = g.room_id
              where g.user_id = new.user_id and r.business_id = v_business and g.room_id <> new.room_id and g.expires_at > now()) then
    return new;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('venue_identity:' || v_business::text, 0));
  update public.venue_identities i
     set nickname_active = not exists (
           select 1 from public.venue_identities o
            where o.business_id = v_business and o.user_id <> new.user_id and o.mode = 'nickname' and o.nickname_active
              and public.venue_nick_key(o.nickname) = public.venue_nick_key(v_nick)
              and (public.venue_is_present(v_business, o.user_id) or public.is_venue_staff(v_business, o.user_id)))
   where i.user_id = new.user_id and i.business_id = v_business;
  return new;
end
$function$;
create or replace trigger trg_venue_identity_on_entry
  after insert or update of expires_at on public.room_geo_presence
  for each row execute function public.venue_identity_on_entry();

-- Nombres para burbujas, citas, Verdad o Reto, etiquetas y chat de Match. NO es un buscador de apodos:
--   · quien está en el local (o es dueño, personal o admin) ve a presentes y a autores de mensajes de 24 h o fijados;
--   · esté o no dentro, ve a quien deslizó él, a quien le dio súper like, a quien tiene con él un match, regalo o chat de Match en ese local, o sale en sus notificaciones de él.
create or replace function public.venue_names(p_business uuid, p_ids uuid[])
 returns table (id uuid, display_name text, username text, mode text)
 language plpgsql stable security definer set search_path to '' as $function$
#variable_conflict use_column
declare v_uid uuid := (select auth.uid()); v_inside boolean;
begin
  if v_uid is null then raise exception 'auth_required' using errcode = '28000'; end if;
  if cardinality(p_ids) > 200 then raise exception 'too_many_ids' using errcode = '22023'; end if;
  v_inside := public.is_venue_staff(p_business, v_uid) or public.is_platform_admin() or public.venue_is_present(p_business, v_uid);
  return query
  select x.uid, s.display_name, s.username, s.mode
    from (select distinct unnest(p_ids) as uid) x
    cross join lateral public.venue_shown(p_business, x.uid, v_uid) s
   where (v_inside and (
            x.uid = v_uid
            -- presentes: con los mismos ocultos que la lista (incógnito, bloqueo, expulsión, suspensión, revisores)
            or (public.venue_is_present(p_business, x.uid)
                and not public.is_blocked(v_uid, x.uid)
                and not exists (select 1 from public.users u where u.id = x.uid
                                  and (u.is_incognito or u.suspended_until > now()))
                and not exists (select 1 from public.bans b where b.user_id = x.uid
                                  and (b.business_id = p_business or b.room_id in (select r.id from public.rooms r where r.business_id = p_business)))
                and (public.review_is_group_business(p_business) or not public.review_is_member(x.uid)))
            or public.is_venue_staff(p_business, x.uid)
            or exists (select 1 from public.messages m join public.rooms r on r.id = m.room_id
                        where m.user_id = x.uid and r.business_id = p_business
                          and (m.created_at > now() - interval '24 hours'
                               or exists (select 1 from public.pinned_messages pm where pm.message_id = m.id)))))
      -- a quien YO deslicé, y el súper like recibido (se enseña en el mazo). Un like o un «pass» ajeno es secreto.
      or exists (select 1 from public.match_swipes w where w.business_id = p_business and w.undone_at is null
                   and ((w.swiper_id = v_uid and w.target_id = x.uid) or (w.swiper_id = x.uid and w.target_id = v_uid and w.action = 'super')))
      or exists (select 1 from public.matches t where t.business_id = p_business
                   and ((t.user_a = v_uid and t.user_b = x.uid) or (t.user_b = v_uid and t.user_a = x.uid)))
      or exists (select 1 from public.gift_offers g where g.business_id = p_business
                   and ((g.from_user_id = v_uid and g.to_user_id = x.uid) or (g.to_user_id = v_uid and g.from_user_id = x.uid)))
      or exists (select 1 from public.dm_conversations d where d.ephemeral_business_id = p_business
                   and ((d.user_a = v_uid and d.user_b = x.uid) or (d.user_b = v_uid and d.user_a = x.uid)))
      -- sus propias notificaciones de este local (solo las escribe el servidor): siguen ahí cuando Match ya se borró
      or exists (select 1 from public.notifications q where q.user_id = v_uid and q.payload ->> 'business_id' = p_business::text
                   and x.uid::text in (q.payload ->> 'from_user_id', q.payload ->> 'other_user_id', q.payload ->> 'to_user_id'));
end
$function$;

-- Panel del local (chat en vivo, Match, Verdad o Reto): solo dueño, personal y admin, sin ventana de tiempo.
create or replace function public.venue_staff_names(p_business uuid, p_ids uuid[])
 returns table (id uuid, display_name text, username text, mode text)
 language plpgsql stable security definer set search_path to '' as $function$
#variable_conflict use_column
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'auth_required' using errcode = '28000'; end if;
  if not (public.is_venue_staff(p_business, v_uid) or public.is_platform_admin()) then raise exception 'not_staff' using errcode = '42501'; end if;
  if cardinality(p_ids) > 200 then raise exception 'too_many_ids' using errcode = '22023'; end if;
  return query
  select x.uid, coalesce(s.display_name, '@' || s.username), s.username, s.mode
    from (select distinct unnest(p_ids) as uid) x
    cross join lateral public.venue_shown(p_business, x.uid, v_uid) s;
end
$function$;

-- El nombre que ponen los push de Match, regalos y chat de Match (send-push, con service_role).
create or replace function public.venue_push_name(p_business uuid, p_user uuid)
 returns text language sql stable security definer set search_path to '' as $function$
  select coalesce(nullif(btrim(s.display_name), ''), '@' || s.username) from public.venue_shown(p_business, p_user, null) s
$function$;

revoke all on function public.venue_nick_key(text) from public, anon, authenticated;
revoke all on function public.venue_is_present(uuid, uuid) from public, anon, authenticated;
revoke all on function public.venue_shown(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.venue_identity_on_entry() from public, anon, authenticated;
revoke all on function public.venue_push_name(uuid, uuid) from public, anon, authenticated;
grant execute on function public.venue_push_name(uuid, uuid) to service_role;
revoke all on function public.my_venue_identity(uuid) from public, anon;
revoke all on function public.set_venue_identity(uuid, text, text) from public, anon;
revoke all on function public.venue_names(uuid, uuid[]) from public, anon;
revoke all on function public.venue_staff_names(uuid, uuid[]) from public, anon;
grant execute on function public.my_venue_identity(uuid) to authenticated, service_role;
grant execute on function public.set_venue_identity(uuid, text, text) to authenticated, service_role;
grant execute on function public.venue_names(uuid, uuid[]) to authenticated, service_role;
grant execute on function public.venue_staff_names(uuid, uuid[]) to authenticated, service_role;

-- ─── Funciones que ya existían, desde su definición vigente: ahora ponen el nombre del local ───

CREATE OR REPLACE FUNCTION public.room_present_people(p_room uuid)
 RETURNS TABLE(id uuid, username text, display_name text, avatar_url text, table_label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select u.id,
         case when p.me or not n.legacy_hidden then n.username end,
         case when p.me or not n.legacy_hidden then n.display_name end,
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
    cross join lateral public.venue_shown(p.business_id, u.id, (select auth.uid())) n
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
   order by p.me desc, p.last_seen_at desc, u.id
   limit 200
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
         case when f.me or not n.legacy_hidden then n.username end,
         case when f.me or not n.legacy_hidden then n.display_name end,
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
    cross join lateral public.venue_shown(f.business_id, u.id, (select auth.uid())) n
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
     and (not f.is_table or f.anchored or f.viewing or f.me)
   order by f.me desc, f.anchored desc, f.last_seen_at desc, u.id
   limit 200
$function$;

CREATE OR REPLACE FUNCTION public.match_card(p_viewer uuid, p_user uuid, p_business_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', u.id, 'username', n.username, 'display_name', n.display_name, 'avatar_url', u.avatar_url, 'bio', u.bio, 'is_verified', u.is_verified,
    'photos', coalesce((select jsonb_agg(p.path order by p.sort, p.created_at) from public.match_photos p where p.user_id = u.id and p.status = 'approved'), '[]'::jsonb),
    'interests', coalesce((select jsonb_agg(ui.interest_key order by ui.interest_key) from public.user_interests ui where ui.user_id = u.id), '[]'::jsonb),
    'common_interests', (select count(*) from public.user_interests a join public.user_interests b on b.interest_key = a.interest_key and b.user_id = p_user where a.user_id = p_viewer),
    'super_liked_me', exists (select 1 from public.match_swipes s where s.business_id = p_business_id and s.swiper_id = p_user and s.target_id = p_viewer and s.action = 'super' and s.undone_at is null)
  )
  from public.users u cross join lateral public.venue_shown(p_business_id, u.id, p_viewer) n where u.id = p_user;
$function$;

CREATE OR REPLACE FUNCTION public.gift_offer_view(p_offer_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g public.gift_offers%rowtype; v_from jsonb; v_to jsonb; v_is_sender boolean;
begin
  select * into g from public.gift_offers where id = p_offer_id;
  if g.id is null or (g.from_user_id <> auth.uid() and g.to_user_id <> auth.uid()) then raise exception 'not_found' using errcode = '42501'; end if;
  v_is_sender := g.from_user_id = auth.uid();
  select jsonb_build_object('id', u.id, 'name', coalesce(n.display_name, '@'||u.username), 'avatar_url', u.avatar_url) into v_from from public.users u cross join lateral public.venue_shown(g.business_id, u.id, auth.uid()) n where u.id = g.from_user_id;
  select jsonb_build_object('id', u.id, 'name', coalesce(n.display_name, '@'||u.username), 'avatar_url', u.avatar_url) into v_to from public.users u cross join lateral public.venue_shown(g.business_id, u.id, auth.uid()) n where u.id = g.to_user_id;
  return jsonb_build_object('id', g.id, 'business_id', g.business_id, 'status', g.status, 'is_sender', v_is_sender, 'from', v_from, 'to', v_to,
    'items', (select jsonb_agg(i - 'price_cents') from jsonb_array_elements(g.items) i), 'item_count', (select sum((i->>'qty')::int) from jsonb_array_elements(g.items) i),
    'note', g.note, 'expires_at', g.expires_at, 'table_label', case when v_is_sender then null else g.table_label end,
    'total_cents', case when v_is_sender then g.total_cents else null end, 'order_id', g.order_id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.report_content(p_content_type text, p_content_id uuid, p_reason text, p_details text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_reported uuid;
  v_business uuid;
  v_venue uuid;
  v_snapshot jsonb;
  v_existing uuid;
  v_id uuid;
  v_details text := nullif(left(trim(coalesce(p_details, '')), 1000), '');
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_content_type not in ('user','post','comment','message','dm_message','story','review') then
    raise exception 'invalid_content_type' using errcode = '22023';
  end if;
  if p_reason not in ('spam','harassment','hate','threat_violence','sexual_content','child_safety','impersonation','copyright','other') then
    raise exception 'invalid_reason' using errcode = '22023';
  end if;
  if p_reason = 'other' and v_details is null then raise exception 'details_required' using errcode = '22023'; end if;
  if p_content_id is null then raise exception 'not_found' using errcode = 'P0002'; end if;

  if p_content_type = 'user' then
    -- 282: the profile itself is public (view public_profiles); someone who blocked the reporter is out, unless they share a DM.
    select u.id, jsonb_build_object('display_name', u.display_name, 'username', u.username, 'avatar_url', u.avatar_url)
      into v_reported, v_snapshot from public.users u
     where u.id = p_content_id
       and (not exists (select 1 from public.blocks k where k.blocker_id = u.id and k.blocked_id = v_uid)
            or exists (select 1 from public.dm_conversations c
                        where c.user_a = least(v_uid, u.id) and c.user_b = greatest(v_uid, u.id)));
  elsif p_content_type = 'post' then
    -- 282: only a post the reporter can see (same rules as posts_read / posts_read_business / "posts: hide hidden")
    select p.user_id, p.business_id, jsonb_build_object('caption', p.caption, 'media_urls', p.media_urls, 'created_at', p.created_at)
      into v_reported, v_business, v_snapshot from public.posts p
     where p.id = p_content_id
       and (p.hidden_at is null or p.user_id = v_uid or public.is_platform_admin())
       and not public.is_blocked(v_uid, p.user_id)
       and ((public.can_view_user_content(v_uid, p.user_id, 'whoSeesMyPosts')
             and (p.user_id = v_uid or not public.is_private_account(p.user_id)
                  or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = p.user_id)))
            or (p.business_id is not null
                and exists (select 1 from public.businesses b where b.id = p.business_id and b.status = 'verified')));
  elsif p_content_type = 'comment' then
    -- 282: only a comment the reporter can see (comments_read on a visible post, not hidden, no block with its author)
    select c.user_id, jsonb_build_object('body', c.body, 'post_id', c.post_id, 'created_at', c.created_at)
      into v_reported, v_snapshot
      from public.comments c join public.posts p on p.id = c.post_id
     where c.id = p_content_id
       and (c.hidden_at is null or c.user_id = v_uid or public.is_platform_admin())
       and not public.is_blocked(v_uid, c.user_id)
       and (c.user_id = v_uid
            or (public.can_view_user_content(v_uid, p.user_id, 'whoSeesMyPosts')
                and not public.is_blocked(v_uid, p.user_id)
                and (p.hidden_at is null or p.user_id = v_uid or public.is_platform_admin())
                and (p.user_id = v_uid or not public.is_private_account(p.user_id)
                     or (p.business_id is not null
                         and exists (select 1 from public.businesses b where b.id = p.business_id and b.status = 'verified'))
                     or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = p.user_id))));
  elsif p_content_type = 'message' then
    select m.user_id, r.business_id,
           jsonb_build_object('body', m.body, 'media_url', m.media_url, 'type', m.type, 'metadata', m.metadata, 'room_id', m.room_id, 'created_at', m.created_at,
                              'card_text', case when m.type = 'tod_draw' then
                                 (select jsonb_object_agg(c.locale, c.body) from public.tod_cards c where c.concept_id = m.metadata->>'concept_id') end)
      into v_reported, v_business, v_snapshot
      from public.messages m join public.rooms r on r.id = m.room_id
     where m.id = p_content_id and public.can_access_room(m.room_id);
  elsif p_content_type = 'dm_message' then
    select d.sender_id,
           jsonb_build_object('body', d.body, 'media_url', d.media_url, 'voice_url', d.voice_url, 'conversation_id', d.conversation_id, 'created_at', d.created_at)
      into v_reported, v_snapshot
      from public.dm_messages d join public.dm_conversations c on c.id = d.conversation_id
     where d.id = p_content_id and (c.user_a = v_uid or c.user_b = v_uid);
  elsif p_content_type = 'story' then
    -- only a story the reporter could see: same visibility as the stories_read policy (not blocked, public or followed), alive, not hidden yet
    select s.user_id, jsonb_build_object('media_url', s.media_url, 'text_overlay', s.text_overlay, 'created_at', s.created_at)
      into v_reported, v_snapshot
      from public.stories s
     where s.id = p_content_id and s.expires_at > now() and s.hidden_at is null
       and (s.user_id = v_uid
            or (not public.is_blocked(v_uid, s.user_id)
                and (not public.is_private_account(s.user_id)
                     or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = s.user_id))));
  elsif p_content_type = 'review' then
    -- 293: only a review the reporter can see (visible, venue visible to them, no block either way with its author)
    select r.user_id, r.business_id,
           jsonb_build_object('body', r.body, 'rating', r.rating, 'business_id', r.business_id, 'response', r.response, 'created_at', r.created_at)
      into v_reported, v_business, v_snapshot
      from public.reviews r
     where r.id = p_content_id and r.status = 'visible' and public.business_visible_to(r.business_id) and not public.is_blocked(v_uid, r.user_id);
  end if;

  if v_snapshot is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  if v_reported = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;
  -- 301: cómo se veía a la persona reportada en el local. En un mensaje el local es seguro; en un reporte de persona se
  -- DEDUCE (los dos presentes ahora en el mismo local) y por eso no se toca reports.business_id.
  if p_content_type = 'message' then
    v_venue := v_business;
  elsif p_content_type = 'user' then
    select r.business_id into v_venue
      from public.room_geo_presence a
      join public.rooms r on r.id = a.room_id
     where a.user_id = v_uid and a.expires_at > now()
       and public.venue_is_present(r.business_id, v_reported)
     order by a.last_seen_at desc limit 1;
  end if;
  if v_venue is not null then
    v_snapshot := v_snapshot || jsonb_build_object('venue', (
      select jsonb_build_object('business_id', b.id, 'business_name', b.name, 'mode', n.mode,
                                'nickname', case when n.mode = 'nickname' then n.display_name end, 'inferred', p_content_type = 'user')
        from public.businesses b cross join lateral public.venue_shown(b.id, v_reported, null) n
       where b.id = v_venue));
  end if;


  perform pg_advisory_xact_lock(hashtextextended('reports:' || v_uid::text, 0));  -- 282: serialises dedupe + daily cap

  select id into v_existing from public.reports
   where reporter_id = v_uid and content_type = p_content_type
     and coalesce(content_id, reported_user_id) = p_content_id
     and created_at > now() - interval '24 hours'
   order by created_at desc limit 1;
  if v_existing is not null then return v_existing; end if;

  if (select count(*) from public.reports where reporter_id = v_uid and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'report_limit' using errcode = '42501';
  end if;

  insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, status, business_id)
  values (v_uid, v_reported, p_content_type, case when p_content_type = 'user' then null else p_content_id end,
          p_reason, v_details, v_snapshot, 'pending', v_business)
  returning id into v_id;
  return v_id;
end;
$function$;
