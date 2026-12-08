-- 287 · Seguridad L4-2 (parte ADITIVA: se puede aplicar ANTES o DESPUÉS de subir la web nueva; la restrictiva es la 288)
-- ESTADO: APLICADA en producción el 2026-12-07 (Planning, MCP).
-- A. Rastro en security_logs de las acciones de administración que no lo dejaban (resto de P05C-03). Mismo formato que admin_suspend_user,
--    admin_set_business_status y admin_grant_role: (actor_id, action, target_type, target_id, detail), escrito DENTRO de la función, nunca desde el navegador.
--    Las funciones que ya existían se reescriben cambiando SOLO lo necesario para registrar: misma firma, mismos errores, mismo resultado.
--    En detail solo van ids, códigos y valores cortos (nunca correos ni textos libres largos; todo recortado a 200 caracteres).
-- B. Nombre del recibo: la regla (40 caracteres, sin controles) pasa a UNA función compartida y un disparador la aplica también al alta de un empleado.
-- No destructiva y re-ejecutable: sin drop/delete/truncate, no cambia ningún dato.

-- ═════════════════════════════════════ A1 · códigos promocionales ═════════════════════════════════════
-- create_promo_code: cuerpo del baseline 245 + una fila de registro antes del return.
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
      insert into public.security_logs (actor_id, action, target_type, target_id, detail)
      values (auth.uid(), 'promo_code_created', 'promo_code', v_row.id,
              left('code=' || v_row.code || ' plan=' || v_row.plan || ' days=' || v_row.trial_days
                   || coalesce(' expires=' || to_char(v_row.expires_at at time zone 'utc', 'YYYY-MM-DD'), ''), 200));
      return v_row;
    exception when unique_violation then
      if v_attempts >= 10 then raise; end if;
    end;
  end loop;
end;
$$;

-- Borrar un código: antes era un `delete` directo desde la web (política «promo_codes_admin_all») que se llevaba redeemed_by sin dejar nada.
-- Ahora pasa por esta función, que registra el código borrado y si estaba canjeado (los códigos son de un solo uso: 0 o 1 canje) y por quién.
-- Devuelve false si el código no existe. La 288 retira el DELETE directo de authenticated.
create or replace function public.admin_delete_promo_code(p_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.promo_codes;
begin
  if (select auth.uid()) is null or not public.is_platform_admin() then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select * into v_row from public.promo_codes where id = p_id;
  if not found then
    return false;
  end if;
  delete from public.promo_codes where id = p_id;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values ((select auth.uid()), 'promo_code_deleted', 'promo_code', p_id,
          left('code=' || v_row.code || ' plan=' || v_row.plan
               || ' redeemed=' || case when v_row.redeemed_by is null then 0 else 1 end
               || coalesce(' redeemed_by=' || v_row.redeemed_by::text, ''), 200));
  return true;
end;
$$;
revoke all on function public.admin_delete_promo_code(uuid) from public, anon;
grant execute on function public.admin_delete_promo_code(uuid) to authenticated, service_role;

-- ═════════════════════════════════════ A2 · afiliados ═════════════════════════════════════
-- record_affiliate_payout: cuerpo del baseline 245 + registro (importe, moneda, método y nº de comisiones; sin nota ni referencia, que son texto libre
-- y ya están en la fila de affiliate_payouts).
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

-- Altas y cambios de afiliados: el panel escribe la tabla directamente (política «affiliates admin all»), así que el rastro va en un disparador.
-- Solo deja fila cuando hay una sesión (auth.uid() no nulo): las rutas del servidor (service_role, migraciones) no son acciones de un administrador.
-- Registra lo que mueve dinero o estado: comisión, estado, retención de pagos y formulario fiscal. Nombre, correo, teléfono y notas no se copian.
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
revoke all on function public.affiliates_admin_audit() from public, anon, authenticated;
grant execute on function public.affiliates_admin_audit() to service_role;

create or replace trigger trg_affiliates_admin_audit
  after insert or update on public.affiliates
  for each row execute function public.affiliates_admin_audit();

-- ═════════════════════════════════════ A3 · modo de revisión ═════════════════════════════════════
-- Cuerpos de la 262 + una fila de registro. review_group_overview y las funciones de lectura no cambian.
create or replace function public.review_mode_set(p_days int) returns timestamptz
language plpgsql volatile security definer set search_path = ''
as $$
declare v_until timestamptz;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_days is null or p_days < 1 or p_days > 30 then raise exception 'invalid_days' using errcode = '22023'; end if;
  v_until := now() + make_interval(days => p_days);
  update public.review_mode set enabled_until = v_until, enabled_by = auth.uid(), updated_at = now() where id;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'review_mode_enabled', 'review_mode', null,
          'days=' || p_days || ' until=' || to_char(v_until at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI"Z"'));
  return v_until;
end;
$$;

create or replace function public.review_mode_off() returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  update public.review_mode set enabled_until = null, enabled_by = auth.uid(), updated_at = now() where id;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'review_mode_disabled', 'review_mode', null, null);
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
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'review_group_member_added', 'user', v_id, 'kind=' || p_kind);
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
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'review_group_business_added', 'business', v_id, null);
  return v_id;
end;
$$;

create or replace function public.review_group_set_status(p_target text, p_ref text, p_status text) returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare n int; v_target uuid;
begin
  if auth.uid() is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_status not in ('active', 'paused', 'retired') then raise exception 'invalid_status' using errcode = '22023'; end if;
  if p_target = 'member' then
    update public.review_group_members m set status = p_status
      from public.users u where u.id = m.user_id and lower(u.username) = lower(btrim(p_ref))
      returning m.user_id into v_target;
  elsif p_target = 'business' then
    update public.review_group_businesses g set status = p_status
      from public.businesses b where b.id = g.business_id and b.slug = btrim(p_ref)
      returning g.business_id into v_target;
  else
    raise exception 'invalid_target' using errcode = '22023';
  end if;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'not_in_group' using errcode = 'P0002'; end if;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'review_group_status_changed', case when p_target = 'member' then 'user' else 'business' end, v_target, 'status=' || p_status);
end;
$$;

-- ═════════════════════════════════════ A4 · fotos de Match ═════════════════════════════════════
-- admin_review_match_photo: cuerpo del baseline 245 + registro solo si la foto existe (si no hay fila, no pasó nada y no se anota nada).
-- El motivo del rechazo se recorta a 200 caracteres, como ya hacía la columna rejection_reason.
create or replace function public.admin_review_match_photo(p_photo_id uuid, p_approve boolean, p_reason text default null::text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  v_n integer;
begin
  if not public.is_platform_admin() then raise exception 'not_admin' using errcode = '42501'; end if;
  perform set_config('app.match_admin_review', 'on', true);
  update public.match_photos
  set status = case when p_approve then 'approved' else 'rejected' end,
      needs_review = false,
      rejection_reason = case when p_approve then null else coalesce(left(p_reason, 200), 'admin_rejected') end,
      reviewed_at = now()
  where id = p_photo_id;
  get diagnostics v_n = row_count;
  if v_n > 0 then
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (auth.uid(), case when p_approve then 'match_photo_approved' else 'match_photo_rejected' end, 'match_photo', p_photo_id,
            case when p_approve then null else coalesce(left(p_reason, 200), 'admin_rejected') end);
  end if;
end;
$$;

-- ═════════════════════════════════════ B2 · nombre del recibo: una sola regla ═════════════════════════════════════
-- receipt_name_normalize: recorta, vacío → NULL, máximo 40 caracteres y sin controles C0/C1, separadores de línea/párrafo, marcas de ancho cero ni de
-- dirección (bidi). Los mismos errores que ya daba owner_set_employee_receipt_name (286). Es la ÚNICA copia de la regla.
create or replace function public.receipt_name_normalize(p_name text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_name text := nullif(btrim(coalesce(p_name, '')), '');
begin
  if v_name is not null then
    if char_length(v_name) > 40 then
      raise exception 'receipt_name_too_long' using errcode = '22023';
    end if;
    if v_name ~ '[[:cntrl:]\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]' then
      raise exception 'receipt_name_invalid_chars' using errcode = '22023';
    end if;
  end if;
  return v_name;
end;
$$;
revoke all on function public.receipt_name_normalize(text) from public, anon;
grant execute on function public.receipt_name_normalize(text) to authenticated, service_role;

-- owner_set_employee_receipt_name (286): mismo cuerpo, la validación llama a la función compartida (mismos errores, mismo orden).
create or replace function public.owner_set_employee_receipt_name(p_employee_id uuid, p_name text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text;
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
  v_name := public.receipt_name_normalize(p_name);
  update public.employees set receipt_display_name = v_name where id = p_employee_id;
  return v_name;
end;
$$;

-- El alta de un empleado inserta en employees (política «owner insert») y ese camino no validaba el nombre. El disparador aplica la misma regla a INSERT
-- y a cualquier UPDATE de la columna. No toca filas ya guardadas (solo se dispara al escribir la columna).
create or replace function public.employees_receipt_name_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.receipt_display_name := public.receipt_name_normalize(new.receipt_display_name);
  return new;
end;
$$;
revoke all on function public.employees_receipt_name_guard() from public, anon, authenticated;
grant execute on function public.employees_receipt_name_guard() to service_role;

create or replace trigger trg_employees_receipt_name_guard
  before insert or update of receipt_display_name on public.employees
  for each row execute function public.employees_receipt_name_guard();
