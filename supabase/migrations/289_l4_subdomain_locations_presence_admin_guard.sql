-- 289 — Seguridad L4-3: lo que encontró la pasada de cierre (N1, N3, N4, N8, N9a, N9b).
-- ESTADO: SIN APLICAR (la aplica Planning por MCP; nunca `supabase db push`).
--
-- Aditiva y sin tocar datos (ningún DELETE/UPDATE/TRUNCATE de filas). Una sección por punto; cada una se puede aplicar sola.
--   1. N1   · businesses.subdomain: nadie lo escribe desde un cliente. Se quita del INSERT de `authenticated`, el guard lo anula para quien no sea admin
--             y los dos disparadores de host impiden que un subdominio sea el slug de OTRO negocio (y al revés). resolve_venue_entry desempata de forma estable.
--   2. N3   · public_locations: la escritura pasa a los administradores de plataforma. La lectura no cambia.
--   3. N4   · room_present_users: lista a quien tenga presencia vigente en CUALQUIER sala del mismo negocio (antes, solo la sala pedida).
--   4. N8   · admin_roles: disparador BEFORE DELETE que impide borrar la última fila super_admin y deja rastro de todo borrado que no pase por admin_revoke_role.
--   5. N9a  · record_affiliate_payout: bloquea las comisiones y exige status = 'pending' en el UPDATE (dos llamadas a la vez no pagan dos veces).
--   6. N9b  · affiliates_admin_audit: un NULL ya no anula la fila de registro.
-- Rollback: supabase/rollbacks/289_l4_subdomain_locations_presence_admin_guard_rollback.sql
-- Prueba local: supabase/scripts/test_289_local.sh

-- ═════════════════════════════════════════ 1 · N1 · subdomain ═════════════════════════════════════════
-- 1a. INSERT de `authenticated`: hoy es de TABLA (GRANT INSERT ON businesses), así que incluye `subdomain`. Postgres no deja quitar una columna a un grant de
--     tabla: se quita el de tabla y se concede por columnas TODAS las actuales menos `subdomain` (lista calculada aquí; la alta de web/app/business/register
--     solo envía columnas de esa lista). Una columna nueva que un cliente inserte tendrá que entrar a este grant, igual que ya pasa con UPDATE (migración 236).
--     Repetible: el REVOKE de tabla también quita los de columna y el GRANT vuelve a ponerlos.
do $$
declare v_cols text;
begin
  select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into v_cols
    from pg_attribute a
   where a.attrelid = 'public.businesses'::regclass and a.attnum > 0 and not a.attisdropped and a.attgenerated = ''
     and a.attname <> 'subdomain';
  if v_cols is null then raise exception '289: could not read the columns of public.businesses'; end if;
  revoke insert on public.businesses from authenticated;
  execute format('grant insert (%s) on public.businesses to authenticated', v_cols);
end $$;

-- 1b. Guard del alta (cuerpo de la 279 + subdomain): quien no es admin de plataforma no puede fijarlo, aunque el permiso volviera.
create or replace function public.businesses_client_insert_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') and not public.is_platform_admin() then
    new.is_verified := false;
    new.verified_at := null;
    new.verified_by := null;
    new.stripe_account_id := null;
    new.stripe_charges_enabled := false;
    new.stripe_payouts_enabled := false;
    new.stripe_details_submitted := false;
    new.referred_by_affiliate_id := null;
    new.affiliate_attributed_at := null;
    new.affiliate_attribution_source := null;
    new.sales_location_id := null;
    new.subdomain := null;
  end if;
  return new;
end;
$$;

-- 1c. Regla cruzada. `slug` y `subdomain` forman el MISMO espacio de nombres (host = subdomain || slug) pero tienen índices únicos separados.
--     Un candado por etiqueta (pg_advisory_xact_lock) serializa dos altas que compitan por el mismo nombre. Solo se comprueba en el alta o cuando la columna cambia.
create or replace function public.validate_business_subdomain()
returns trigger
language plpgsql set search_path = 'public'
as $$
begin
  if new.subdomain is null then return new; end if;
  new.subdomain := lower(new.subdomain);
  if new.subdomain !~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' then raise exception 'subdomain_invalid' using errcode = '22023'; end if;
  if new.subdomain = any (public.reserved_business_labels()) then
    raise exception 'subdomain_reserved' using errcode = '22023';
  end if;
  if tg_op = 'INSERT' or new.subdomain is distinct from old.subdomain then
    perform pg_advisory_xact_lock(hashtextextended('business_host:' || new.subdomain, 0));
    if exists (select 1 from public.businesses b where b.slug = new.subdomain and b.id <> new.id) then
      raise exception 'subdomain_taken' using errcode = '22023';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.validate_business_slug()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.slug is not distinct from old.slug then return new; end if;
  if new.slug = any (public.reserved_business_labels()) then
    raise exception 'slug_reserved' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('business_host:' || new.slug, 0));
  if exists (select 1 from public.businesses b where b.subdomain = new.slug and b.id <> new.id) then
    raise exception 'slug_taken' using errcode = '22023';
  end if;
  return new;
end;
$$;

-- 1d. resolve_venue_entry: el cuerpo vigente (262, con el filtro del grupo de prueba) tal cual, con un desempate estable al final del ORDER BY (hoy dos locales con el mismo nombre en
--     subdomain y slug dejaban el resultado al azar del plan). Misma firma, mismas columnas, mismos permisos (create or replace los conserva).
CREATE OR REPLACE FUNCTION public.resolve_venue_entry(p_venue text DEFAULT NULL::text, p_label text DEFAULT NULL::text, p_code text DEFAULT NULL::text, p_token text DEFAULT NULL::text)
 RETURNS TABLE(business_id uuid, business_name text, business_slug text, logo_url text, room_id uuid, table_label text, table_qr_token text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_venue text := nullif(lower(btrim(p_venue)), '');
  v_biz   uuid;
  v_room  uuid;
  v_label text;
  v_ttok  text;
begin
  if nullif(btrim(p_token), '') is not null then
    select r.business_id, r.id into v_biz, v_room
    from public.rooms r
    join public.businesses b on b.id = r.business_id
    where r.qr_token = btrim(p_token) and r.is_active and b.is_active
      and (v_venue is null or b.subdomain = v_venue or b.slug = v_venue);
  elsif v_venue is not null then
    select b.id into v_biz
    from public.businesses b
    where b.is_active and (b.subdomain = v_venue or b.slug = v_venue)
    order by (b.subdomain = v_venue) desc nulls last, b.created_at asc, b.id asc
    limit 1;

    if v_biz is not null and nullif(btrim(p_label), '') is not null and nullif(btrim(p_code), '') is not null then
      select t.label, t.qr_token into v_label, v_ttok
      from public.tables t
      where t.business_id = v_biz and t.is_active
        and lower(t.label) in (lower(btrim(p_label)), 't' || lower(btrim(p_label)), 'mesa ' || lower(btrim(p_label)))
        and t.short_code = lower(btrim(p_code))
      limit 1;
      if v_label is null then
        return;
      end if;
    end if;
  end if;

  if v_biz is null then
    return;
  end if;
  if not public.business_visible_to(v_biz) then
    return;  -- local del grupo de prueba (262): para quien no es del grupo, es como si no existiera
  end if;

  if v_room is null then
    select r.id into v_room
    from public.rooms r
    where r.business_id = v_biz and r.is_active and r.parent_room_id is null
    order by r.is_main desc, r.sort asc nulls last, r.created_at asc
    limit 1;
  end if;

  if v_room is null then
    return;
  end if;

  return query
    select b.id, b.name, b.slug, b.logo_url, v_room, v_label, v_ttok
    from public.businesses b where b.id = v_biz;
end;
$function$;

-- ═════════════════════════════════════════ 2 · N3 · public_locations ═════════════════════════════════════════
-- Solo la escribe web/app/super-admin/locations (administradores de plataforma). Ni el build 20 ni ninguna función la usan. La política de escritura
-- era «created_by = auth.uid()»: cualquier cuenta podía crear (y editar y borrar) sus propias filas. Ahora exige is_platform_admin(). Lectura sin cambios.
alter policy "public_locations_admin_write" on public.public_locations
  using (public.is_platform_admin())
  with check (public.is_platform_admin());

-- ═════════════════════════════════════════ 3 · N4 · presencia por negocio ═════════════════════════════════════════
-- La presencia se escribe para la sala por la que se entra (check_geofence_and_join_room), así que quien entra por otra sala raíz del mismo local no
-- aparecía en la lista de quien entró por la principal, ni al revés. Misma firma, columnas, orden y límite. Sigue exigiendo can_access_room(p_room).
-- Las personas son las que tienen presencia vigente en CUALQUIER sala del mismo negocio que p_room, una sola vez cada una, con los mismos filtros
-- (bloqueo en ambos sentidos, suspensión, incógnito, grupo de revisión) y una expulsión más estricta: si la persona tiene una expulsión en ESTE negocio
-- (de cualquier sala o de todo el local) no aparece, esté en la sala que esté.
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

-- ═════════════════════════════════════════ 4 · N8 · admin_roles ═════════════════════════════════════════
-- Un administrador que borra su cuenta perdía su fila por ON DELETE CASCADE sin pasar por admin_revoke_role (se saltaba «last_super_admin» y no dejaba rastro).
-- El disparador vale para cualquier camino (cascada, SQL del servicio, un DELETE directo):
--   · no deja borrar la última fila super_admin (mismo error que admin_revoke_role: last_super_admin);
--   · si el borrado NO viene de admin_revoke_role (que marca la transacción y ya registra por su cuenta), escribe una fila en security_logs.
-- admin_revoke_role: el cuerpo de la 284 + la marca de transacción (set_config local) justo antes del DELETE. La marca solo evita el segundo registro: no abre ningún permiso.
create or replace function public.admin_roles_guard_delete()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if old.role = 'super_admin'
     and not exists (select 1 from public.admin_roles r where r.role = 'super_admin' and r.user_id <> old.user_id) then
    raise exception 'last_super_admin' using errcode = '22023';
  end if;
  if coalesce(current_setting('app.admin_role_revoke', true), '') <> 'on' then
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values ((select auth.uid()), 'admin_role_deleted_outside_function', 'user', old.user_id, left('role=' || coalesce(old.role, '-') || ' by=' || current_user, 200));
  end if;
  return old;
end;
$$;
revoke all on function public.admin_roles_guard_delete() from public, anon, authenticated;
grant execute on function public.admin_roles_guard_delete() to service_role;

create or replace trigger trg_admin_roles_guard_delete
  before delete on public.admin_roles
  for each row execute function public.admin_roles_guard_delete();

create or replace function public.admin_revoke_role(p_user uuid, p_role text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null or not exists (select 1 from public.admin_roles r where r.user_id = v_uid and r.role = 'super_admin') then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_user is null or p_role is null then raise exception 'invalid_target' using errcode = '22023'; end if;
  if p_user = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('admin_roles', 0));

  if not exists (select 1 from public.admin_roles r where r.user_id = p_user and r.role = p_role) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if p_role = 'super_admin'
     and not exists (select 1 from public.admin_roles r where r.role = 'super_admin' and r.user_id <> p_user) then
    raise exception 'last_super_admin' using errcode = '22023';
  end if;

  perform set_config('app.admin_role_revoke', 'on', true);
  delete from public.admin_roles r where r.user_id = p_user and r.role = p_role;
  perform set_config('app.admin_role_revoke', 'off', true);
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (v_uid, 'admin_role_revoked', 'user', p_user, p_role);
end;
$$;

-- ═════════════════════════════════════════ 5 · N9a · record_affiliate_payout ═════════════════════════════════════════
-- Cuerpo de la 287 con dos cambios: las comisiones a pagar se leen FOR UPDATE (una segunda llamada espera y, al volver a mirar, ya no las ve «pending»)
-- y el UPDATE exige status = 'pending' y comprueba que actualizó TODAS las que sumó el pago. Mismas condiciones, mismos errores, mismo resultado.
create or replace function public.record_affiliate_payout(p_affiliate_id uuid, p_commission_ids uuid[] default null::uuid[], p_method text default null::text, p_reference text default null::text, p_note text default null::text)
returns public.affiliate_payouts
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_global_ok boolean;
  v_clawback  integer;
  v_aff       public.affiliates;
  v_payout    public.affiliate_payouts;
  v_total     bigint;
  v_currency  text;
  v_ids       uuid[];
  v_updated   integer;
begin
  if not public.is_platform_admin() then
    raise exception 'not authorized';
  end if;

  select affiliate_payouts_enabled, affiliate_clawback_days
    into v_global_ok, v_clawback
  from public.platform_config where id = true;
  if not coalesce(v_global_ok, true) then
    raise exception 'payouts globally paused';
  end if;

  select * into v_aff from public.affiliates where id = p_affiliate_id;
  if not found then raise exception 'affiliate not found'; end if;
  if v_aff.payouts_held then raise exception 'affiliate payouts held'; end if;
  if v_aff.status = 'terminated' then raise exception 'affiliate terminated'; end if;
  if not v_aff.tax_form_on_file then raise exception 'tax form not on file'; end if;

  with due as (
    select id, commission_amount_cents, currency
      from public.affiliate_commissions
     where affiliate_id = p_affiliate_id
       and status = 'pending'
       and created_at <= now() - make_interval(days => v_clawback)
       and (p_commission_ids is null or id = any(p_commission_ids))
       for update
  )
  select coalesce(array_agg(id), '{}'), coalesce(sum(commission_amount_cents), 0), coalesce(min(currency), 'usd')
    into v_ids, v_total, v_currency
  from due;

  if array_length(v_ids, 1) is null then
    raise exception 'no payable commissions';
  end if;

  insert into public.affiliate_payouts
    (affiliate_id, amount_cents, currency, method, reference, note, created_by, paid_at)
  values
    (p_affiliate_id, v_total, v_currency, p_method, p_reference, p_note, auth.uid(), now())
  returning * into v_payout;

  update public.affiliate_commissions
  set status = 'paid', payout_id = v_payout.id
  where id = any(v_ids) and status = 'pending';
  get diagnostics v_updated = row_count;
  if v_updated <> array_length(v_ids, 1) then
    raise exception 'commissions changed during payout';
  end if;

  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'affiliate_payout_recorded', 'affiliate', p_affiliate_id,
          left('payout=' || v_payout.id || ' amount_cents=' || v_total || ' ' || v_currency
               || ' commissions=' || array_length(v_ids, 1) || coalesce(' method=' || left(p_method, 40), ''), 200));

  return v_payout;
end;
$$;

-- ═════════════════════════════════════════ 6 · N9b · affiliates_admin_audit ═════════════════════════════════════════
-- Cuerpo de la 287; cada valor entra con coalesce: un NULL (p. ej. old.commission_pct sin dato) anulaba toda la concatenación y no quedaba fila de registro.
create or replace function public.affiliates_admin_audit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_changes text := '';
begin
  if (select auth.uid()) is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values ((select auth.uid()), 'affiliate_created', 'affiliate', new.id,
            left('number=' || coalesce(new.affiliate_number::text, '-') || ' commission_pct=' || coalesce(new.commission_pct::text, '-')
                 || ' status=' || coalesce(new.status::text, '-'), 200));
    return new;
  end if;
  if new.commission_pct is distinct from old.commission_pct then
    v_changes := v_changes || '; commission_pct ' || coalesce(old.commission_pct::text, '-') || '->' || coalesce(new.commission_pct::text, '-');
  end if;
  if new.status is distinct from old.status then
    v_changes := v_changes || '; status ' || coalesce(old.status::text, '-') || '->' || coalesce(new.status::text, '-');
  end if;
  if new.payouts_held is distinct from old.payouts_held then
    v_changes := v_changes || '; payouts_held ' || coalesce(old.payouts_held::text, '-') || '->' || coalesce(new.payouts_held::text, '-');
  end if;
  if new.tax_form_on_file is distinct from old.tax_form_on_file then
    v_changes := v_changes || '; tax_form_on_file ' || coalesce(old.tax_form_on_file::text, '-') || '->' || coalesce(new.tax_form_on_file::text, '-');
  end if;
  if new.tax_form_type is distinct from old.tax_form_type then
    v_changes := v_changes || '; tax_form_type ' || coalesce(old.tax_form_type, '-') || '->' || coalesce(new.tax_form_type, '-');
  end if;
  if v_changes <> '' then
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values ((select auth.uid()), 'affiliate_updated', 'affiliate', new.id, left(substr(v_changes, 3), 200));
  end if;
  return new;
end;
$$;
