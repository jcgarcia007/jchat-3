-- Rollback de 280. DESTRUCTIVO (quita políticas y funciones): lo ejecuta Juan en el SQL Editor. Devuelve las 4 funciones y el disparador al estado de 245.

do $$ declare t text; begin
  foreach t in array array['menu_item_photos','stock_by_location','stock_movements','menu_item_costs','menu_items','menu_item_modifier_groups',
                           'table_waiters','employees','offers','rooms','bans','moderation_logs','pinned_messages','radius_increase_requests'] loop
    execute format('drop policy if exists "l1 same business insert" on public.%I', t);
    execute format('drop policy if exists "l1 same business update" on public.%I', t);
  end loop;
end $$;
drop function if exists public.room_belongs_to_business(uuid, uuid);
drop function if exists public.message_pinnable_in_room(uuid, uuid);
drop function if exists public.custom_role_belongs_to_business(uuid, uuid);

CREATE OR REPLACE FUNCTION "public"."inventory_set_location_qty"("p_business_id" "uuid", "p_menu_item_id" "uuid", "p_location_id" "uuid", "p_qty" integer, "p_reason" "text" DEFAULT 'count'::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE v_old integer; v_delta integer;
BEGIN
  IF NOT public.inv_can_manage(p_business_id) THEN RAISE EXCEPTION 'forbidden' USING errcode='42501'; END IF;
  IF p_qty < 0 THEN RAISE EXCEPTION 'qty must be >= 0'; END IF;

  SELECT qty INTO v_old FROM public.stock_by_location
   WHERE menu_item_id = p_menu_item_id AND location_id = p_location_id;

  IF v_old IS NULL THEN
    INSERT INTO public.stock_by_location (business_id, menu_item_id, location_id, qty)
    VALUES (p_business_id, p_menu_item_id, p_location_id, p_qty);
    v_delta := p_qty;
  ELSE
    UPDATE public.stock_by_location SET qty = p_qty, updated_at = now()
     WHERE menu_item_id = p_menu_item_id AND location_id = p_location_id;
    v_delta := p_qty - v_old;
  END IF;

  IF v_delta <> 0 THEN
    INSERT INTO public.stock_movements (menu_item_id, business_id, delta, reason, created_by)
    VALUES (p_menu_item_id, p_business_id, v_delta, 'count_adj:'||COALESCE(p_reason,'count'), auth.uid());
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION "public"."inventory_transfer"("p_business_id" "uuid", "p_menu_item_id" "uuid", "p_from_location" "uuid", "p_to_location" "uuid", "p_qty" integer) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE v_from integer;
BEGIN
  IF NOT public.inv_can_manage(p_business_id) THEN RAISE EXCEPTION 'forbidden' USING errcode='42501'; END IF;
  IF p_qty <= 0 THEN RAISE EXCEPTION 'qty must be > 0'; END IF;
  IF p_from_location = p_to_location THEN RAISE EXCEPTION 'from and to must differ'; END IF;

  SELECT qty INTO v_from FROM public.stock_by_location
   WHERE menu_item_id = p_menu_item_id AND location_id = p_from_location;
  IF v_from IS NULL OR v_from < p_qty THEN RAISE EXCEPTION 'insufficient stock at source'; END IF;

  -- Restar del origen
  UPDATE public.stock_by_location SET qty = qty - p_qty, updated_at = now()
   WHERE menu_item_id = p_menu_item_id AND location_id = p_from_location;

  -- Sumar al destino (upsert)
  INSERT INTO public.stock_by_location (business_id, menu_item_id, location_id, qty)
  VALUES (p_business_id, p_menu_item_id, p_to_location, p_qty)
  ON CONFLICT (menu_item_id, location_id)
  DO UPDATE SET qty = public.stock_by_location.qty + EXCLUDED.qty, updated_at = now();

  -- Registrar los dos movimientos (el total no cambia; el trigger recalcula igual)
  INSERT INTO public.stock_movements (menu_item_id, business_id, delta, reason, created_by)
  VALUES (p_menu_item_id, p_business_id, -p_qty, 'transfer_out', auth.uid()),
         (p_menu_item_id, p_business_id,  p_qty, 'transfer_in',  auth.uid());
END;
$$;

CREATE OR REPLACE FUNCTION "public"."sbl_sync_total"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
DECLARE
  v_item uuid;
  v_total integer;
BEGIN
  v_item := COALESCE(NEW.menu_item_id, OLD.menu_item_id);
  SELECT COALESCE(SUM(qty), 0) INTO v_total
  FROM public.stock_by_location WHERE menu_item_id = v_item;
  UPDATE public.menu_items SET stock_count = v_total WHERE id = v_item;
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_business_radius_cap"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  cap       integer;
  has_grant boolean;
begin
  select coalesce(business_radius_max_m, 50)
    into cap
    from public.platform_config
   where id = true;

  cap := coalesce(cap, 50);

  if new.geofence_radius_m is null or new.geofence_radius_m <= cap then
    return new;
  end if;

  if public.is_platform_admin() then
    return new;
  end if;

  select exists (
    select 1
      from public.radius_increase_requests r
     where r.business_id = new.id
       and r.status = 'approved'
       and r.requested_radius_m >= new.geofence_radius_m
  ) into has_grant;

  if has_grant then
    return new;
  end if;

  raise exception
    'geofence_radius_m % exceeds the % m cap without an approved radius increase request',
    new.geofence_radius_m, cap
    using errcode = 'check_violation';
end;
$$;

CREATE OR REPLACE TRIGGER "trg_enforce_business_radius_cap" BEFORE INSERT OR UPDATE OF "geofence_radius_m" ON "public"."businesses" FOR EACH ROW EXECUTE FUNCTION "public"."enforce_business_radius_cap"();
