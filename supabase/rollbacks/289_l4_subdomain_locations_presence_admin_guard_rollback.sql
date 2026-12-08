-- Rollback de 289. Lo ejecuta Juan en el SQL Editor. No toca datos (las filas de security_logs que dejó se conservan).
-- Devuelve cada función a su cuerpo anterior (279, 283, 228, 282, 284, 287), la política de public_locations a la de la baseline y el INSERT de
-- `authenticated` sobre businesses a permiso de tabla. Después de este rollback N1 y N3 vuelven a estar abiertas.

-- 4. N8: fuera el disparador (admin_revoke_role vuelve a su cuerpo de la 284, sin la marca de transacción).
drop trigger if exists trg_admin_roles_guard_delete on public.admin_roles;
drop function if exists public.admin_roles_guard_delete();

-- 4. admin_revoke_role (284)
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

  delete from public.admin_roles r where r.user_id = p_user and r.role = p_role;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (v_uid, 'admin_role_revoked', 'user', p_user, p_role);
end;
$$;

-- 5. record_affiliate_payout (287)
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

  select coalesce(array_agg(id), '{}'), coalesce(sum(commission_amount_cents),0), coalesce(min(currency),'usd')
    into v_ids, v_total, v_currency
  from public.affiliate_commissions
  where affiliate_id = p_affiliate_id
    and status = 'pending'
    and created_at <= now() - make_interval(days => v_clawback)
    and (p_commission_ids is null or id = any(p_commission_ids));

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
  where id = any(v_ids);

  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'affiliate_payout_recorded', 'affiliate', p_affiliate_id,
          left('payout=' || v_payout.id || ' amount_cents=' || v_total || ' ' || v_currency
               || ' commissions=' || array_length(v_ids, 1) || coalesce(' method=' || left(p_method, 40), ''), 200));

  return v_payout;
end;
$$;

-- 6. affiliates_admin_audit (287)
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
            left('number=' || new.affiliate_number || ' commission_pct=' || new.commission_pct || ' status=' || new.status, 200));
    return new;
  end if;
  if new.commission_pct is distinct from old.commission_pct then
    v_changes := v_changes || '; commission_pct ' || old.commission_pct || '->' || new.commission_pct;
  end if;
  if new.status is distinct from old.status then
    v_changes := v_changes || '; status ' || old.status || '->' || new.status;
  end if;
  if new.payouts_held is distinct from old.payouts_held then
    v_changes := v_changes || '; payouts_held ' || old.payouts_held || '->' || new.payouts_held;
  end if;
  if new.tax_form_on_file is distinct from old.tax_form_on_file then
    v_changes := v_changes || '; tax_form_on_file ' || old.tax_form_on_file || '->' || new.tax_form_on_file;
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

-- 3. room_present_users (282)
create or replace function public.room_present_users(p_room uuid)
returns table (id uuid, username text, display_name text, avatar_url text)
language sql stable security definer set search_path = ''
as $$
  select u.id, u.username, u.display_name, u.avatar_url
    from public.room_geo_presence g
    join public.rooms r on r.id = g.room_id
    join public.users u on u.id = g.user_id
   where g.room_id = p_room
     and (select auth.uid()) is not null
     and public.can_access_room(p_room)
     and g.expires_at > now()
     and not public.is_blocked((select auth.uid()), g.user_id)
     and not public.is_banned_from_room(p_room, g.user_id)
     and (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
     and (public.review_is_group_business(r.business_id) or not public.review_is_member(g.user_id))
   order by (g.user_id = (select auth.uid())) desc, g.last_seen_at desc, g.user_id
   limit 200
$$;
comment on function public.room_present_users(uuid) is
  'Present people of one room (room_geo_presence not expired). Empty for anyone who cannot access the room right now (can_access_room).';

-- 2. public_locations: la política de escritura de la baseline (245).
alter policy "public_locations_admin_write" on public.public_locations
  using (created_by = auth.uid())
  with check (created_by = auth.uid());

-- 1d. resolve_venue_entry (262)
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
    order by (b.subdomain = v_venue) desc nulls last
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

-- 1c. validate_business_slug y validate_business_subdomain (283)
create or replace function public.validate_business_slug()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.slug is not distinct from old.slug then return new; end if;
  if new.slug = any (public.reserved_business_labels()) then
    raise exception 'slug_reserved' using errcode = '22023';
  end if;
  return new;
end;
$$;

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
  return new;
end;
$$;

-- 1b. businesses_client_insert_guard (279)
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
  end if;
  return new;
end;
$$;

-- 1a. INSERT de authenticated sobre businesses: otra vez permiso de tabla.
grant insert on public.businesses to authenticated;
