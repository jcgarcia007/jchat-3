-- Rollback de 287. Lo ejecuta Juan en el SQL Editor. No toca datos (las filas de security_logs que dejó se conservan).
-- Devuelve las funciones reescritas a sus cuerpos anteriores (baseline 245, 262 y 286) y quita lo nuevo. Hacerlo DESPUÉS del rollback de 288 si ambas están puestas.

drop trigger if exists trg_employees_receipt_name_guard on public.employees;
drop function if exists public.employees_receipt_name_guard();
drop trigger if exists trg_affiliates_admin_audit on public.affiliates;
drop function if exists public.affiliates_admin_audit();
drop function if exists public.admin_delete_promo_code(uuid);

-- owner_set_employee_receipt_name (286): cuerpo con la validación escrita dentro; después se quita la función compartida.
create or replace function public.owner_set_employee_receipt_name(p_employee_id uuid, p_name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := nullif(btrim(coalesce(p_name, '')), '');
begin
  if (select auth.uid()) is null then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if not exists (
    select 1
      from public.employees e
      join public.businesses b on b.id = e.business_id
     where e.id = p_employee_id and b.owner_id = (select auth.uid())
  ) then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if v_name is not null then
    if char_length(v_name) > 40 then
      raise exception 'receipt_name_too_long' using errcode = '22023';
    end if;
    -- controles C0/C1, separadores de línea/párrafo, marcas de ancho cero y de dirección (bidi): no tienen sitio en un recibo impreso.
    if v_name ~ '[[:cntrl:]\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]' then
      raise exception 'receipt_name_invalid_chars' using errcode = '22023';
    end if;
  end if;
  update public.employees set receipt_display_name = v_name where id = p_employee_id;
  return v_name;
end;
$$;
drop function if exists public.receipt_name_normalize(text);

create or replace function public.create_promo_code(p_plan text, p_trial_days integer, p_expires_at timestamp with time zone default null::timestamp with time zone)
returns public.promo_codes
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_alphabet text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text; v_i int; v_attempts int := 0; v_row public.promo_codes;
begin
  if not public.is_platform_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  if p_plan not in ('business','pro') then
    raise exception 'INVALID_PLAN' using errcode = 'P0001';
  end if;
  if p_trial_days is null or p_trial_days <= 0 then
    raise exception 'INVALID_TRIAL_DAYS' using errcode = 'P0001';
  end if;

  loop
    v_attempts := v_attempts + 1;
    v_code := '';
    for v_i in 1..12 loop
      v_code := v_code || substr(v_alphabet, 1 + floor(random()*length(v_alphabet))::int, 1);
    end loop;
    begin
      insert into public.promo_codes (code, plan, trial_days, expires_at, created_by)
      values (v_code, p_plan, p_trial_days, p_expires_at, auth.uid())
      returning * into v_row;
      return v_row;
    exception when unique_violation then
      if v_attempts >= 10 then raise; end if;
    end;
  end loop;
end;
$$;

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

  return v_payout;
end;
$$;

create or replace function public.review_mode_set(p_days int) returns timestamptz
language plpgsql volatile security definer set search_path = ''
as $$
declare v_until timestamptz;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_days is null or p_days < 1 or p_days > 30 then raise exception 'invalid_days' using errcode = '22023'; end if;
  v_until := now() + make_interval(days => p_days);
  update public.review_mode set enabled_until = v_until, enabled_by = auth.uid(), updated_at = now() where id;
  return v_until;
end;
$$;

create or replace function public.review_mode_off() returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  update public.review_mode set enabled_until = null, enabled_by = auth.uid(), updated_at = now() where id;
end;
$$;

create or replace function public.review_group_add_member(p_username text, p_kind text) returns uuid
language plpgsql volatile security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_kind not in ('reviewer', 'qa') then raise exception 'invalid_kind' using errcode = '22023'; end if;
  select u.id into v_id from public.users u where lower(u.username) = lower(btrim(p_username));
  if v_id is null then raise exception 'user_not_found' using errcode = 'P0002'; end if;
  insert into public.review_group_members (user_id, kind, status) values (v_id, p_kind, 'active')
  on conflict (user_id) do update set kind = excluded.kind, status = 'active';
  return v_id;
end;
$$;

create or replace function public.review_group_add_business(p_slug text) returns uuid
language plpgsql volatile security definer set search_path = ''
as $$
declare v_id uuid;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  select b.id into v_id from public.businesses b where b.slug = btrim(p_slug);
  if v_id is null then raise exception 'business_not_found' using errcode = 'P0002'; end if;
  insert into public.review_group_businesses (business_id, status) values (v_id, 'active')
  on conflict (business_id) do update set status = 'active';
  return v_id;
end;
$$;

create or replace function public.review_group_set_status(p_target text, p_ref text, p_status text) returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare n int;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_status not in ('active', 'paused', 'retired') then raise exception 'invalid_status' using errcode = '22023'; end if;
  if p_target = 'member' then
    update public.review_group_members m set status = p_status
      from public.users u where u.id = m.user_id and lower(u.username) = lower(btrim(p_ref));
  elsif p_target = 'business' then
    update public.review_group_businesses g set status = p_status
      from public.businesses b where b.id = g.business_id and b.slug = btrim(p_ref);
  else
    raise exception 'invalid_target' using errcode = '22023';
  end if;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'not_in_group' using errcode = 'P0002'; end if;
end;
$$;

create or replace function public.admin_review_match_photo(p_photo_id uuid, p_approve boolean, p_reason text default null::text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if not public.is_platform_admin() then raise exception 'not_admin' using errcode = '42501'; end if;
  perform set_config('app.match_admin_review', 'on', true);
  update public.match_photos
  set status = case when p_approve then 'approved' else 'rejected' end,
      needs_review = false,
      rejection_reason = case when p_approve then null else coalesce(left(p_reason, 200), 'admin_rejected') end,
      reviewed_at = now()
  where id = p_photo_id;
end;
$$;
