-- 302 · Un apodo no puede ser igual al nombre con el que se ve a otra persona presente en el local (o del personal).
-- Necesita la 301. No destructiva e idempotente. Rollback: supabase/rollbacks/302_nickname_vs_shown_names_rollback.sql
--
-- Limitaciones (a propósito):
--   · Caso inverso: si entra alguien cuyo nombre coincide con el apodo activo de otra persona, no se le quita nada a nadie.
--   · Guardar sin cambios un apodo ya activo no se vuelve a comparar.
--   · Se compara al elegir y al entrar; un cambio posterior de nombre o de modo de la otra persona no se revisa.

-- ¿El apodo p_nick es igual al nombre con el que se ve a OTRA persona presente (o del personal)?
--   · modo nombre: su nombre y su usuario · modo usuario: su usuario · apodo activo: nada real (no se desenmascara a nadie)
--   · nombre oculto antiguo, incógnito, suspendidos, expulsados, bloqueados y revisores fuera de su grupo: no se comparan
--   · solo responde a quien puede ver la lista de personas (o es personal). set_venue_identity no lo exige: sin esto, alguien de
--     fuera, expulsado o sin la contraseña podría probar nombres y saber quién está en el local. A quien elige antes de entrar
--     se le comprueba al entrar (auth.uid() es quien entra: la presencia la crean sus propias RPC).
create or replace function public.venue_nick_clashes_shown(p_business uuid, p_user uuid, p_nick text)
 returns boolean language sql stable security definer set search_path to '' as $function$
  with k as (select public.venue_nick_key(p_nick) as key)
  select exists (
    select 1
      from k
      join (select g.user_id from public.room_geo_presence g join public.rooms r on r.id = g.room_id
             where r.business_id = p_business and g.expires_at > now()
            union select v.user_id from public.venue_room_views v
             where v.business_id = p_business and v.seen_at > now() - interval '2 minutes'
            union select b.owner_id from public.businesses b where b.id = p_business
            union select e.user_id from public.employees e where e.business_id = p_business) c on true
      join public.users u on u.id = c.user_id
     cross join lateral public.venue_shown(p_business, u.id, null) n
     where char_length(k.key) >= 2
       -- quien pregunta tiene que poder ver la lista: la misma regla (can_access_room), no solo tener presencia
       and (public.is_venue_staff(p_business, p_user)
            or (p_user = (select auth.uid())
                and exists (select 1 from public.rooms ar where ar.business_id = p_business and public.can_access_room(ar.id))))
       and u.id <> p_user
       and (public.venue_is_present(p_business, u.id) or public.is_venue_staff(p_business, u.id))
       and not n.legacy_hidden
       and not coalesce(u.is_incognito, false)
       and (u.suspended_until is null or u.suspended_until <= now())
       and not public.is_blocked(p_user, u.id)
       and not exists (select 1 from public.bans x
                        where x.user_id = u.id
                          and (x.business_id = p_business
                               or x.room_id in (select r2.id from public.rooms r2 where r2.business_id = p_business)))
       and (public.review_is_group_business(p_business) or not public.review_is_member(u.id))
       and ((n.mode = 'name' and public.venue_nick_key(u.display_name) = k.key)
            or (n.mode in ('name', 'username') and public.venue_nick_key(u.username) = k.key)))
$function$;
revoke all on function public.venue_nick_clashes_shown(uuid, uuid, text) from public, anon, authenticated;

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
    -- 302: tampoco igual al nombre con el que se ve a otra persona presente (mismo error: no se dice con qué chocó).
    -- A quien ya se le ve con ese mismo apodo no se le vuelve a comparar: «Listo» sin cambios no da error.
    if not coalesce(v_old.mode = 'nickname' and v_old.nickname_active and not v_changed, false)
       and public.venue_nick_clashes_shown(p_business, v_uid, v_nick) then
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
           and not public.venue_nick_clashes_shown(v_business, new.user_id, v_nick)
   where i.user_id = new.user_id and i.business_id = v_business;
  return new;
end
$function$;
