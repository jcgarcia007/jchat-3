-- 279: Lote H — arreglos de seguridad del servidor + interruptor de pagos. APLICADA en producción (comprobada por Planning el 2026-12-01; fecha de aplicación no registrada).
-- Reversión: supabase/rollbacks/279_security_h_payments_switch_rollback.sql · Prueba local: bash supabase/scripts/test_279_local.sh
--
-- Idempotente: create or replace / add if not exists / alter policy / bloques DO que comprueban antes de crear. Sin DROP ni DELETE de datos.
-- ORDEN DE DESPLIEGUE: ver el informe del Lote H. Resumen: (1) esta migración, (2) funciones edge (leen platform_flags; sin ella fallan cerradas),
-- (3) web y app (columnas explícitas ya están; la 279 no rompe a los clientes actuales).
--
--  A1  DB-6   businesses: un alta desde el cliente no puede traer verificación, cuenta de Stripe ni atribución de afiliado (trigger BEFORE INSERT).
--  A2  DB-5   businesses: anon pierde el SELECT de tabla y recibe solo las columnas que pinta la web pública.
--  A3  DB-1   storage.objects: nadie lista los buckets públicos (los archivos siguen sirviéndose por su URL pública); cada usuario conserva SELECT de lo suyo.
--  A4  DB-2   reports: un INSERT directo del cliente no puede fijar estado, prioridad, resolución, nota, evidencia ni snapshot; tope de 20 al día.
--  A5         menu_items: la lectura pública exige local visible y producto publicado (dueño, personal y super-admin ven todo).
--  A6  MOB-2  dm_messages / messages: media_url / voice_url solo aceptan el Storage del proyecto y la carpeta del propio autor;
--             dm_photo_set_verdict: un rechazo por origen no válido ya no crea un reporte «explicit photo detected».
--  A8         platform_flags + platform_payments_enabled(): interruptor de pagos (apagado por defecto: opción A, sin pagos en la app).
--  (A7 MOB-1 canales privados: NO va aquí, ver supabase/migrations_draft/A7_realtime_room_policies.sql y el informe.)

-- ═════════════════════════════════════════════════ A1 · DB-6 ═════════════════════════════════════════════════
-- La política «businesses: owner insert» solo comprueba owner_id, status y plan, pero authenticated tiene INSERT sobre estas columnas.
-- El alta legítima (web/app/business/register/page.tsx) NO envía ninguna: la verificación la hace un administrador, la cuenta de Stripe la crea
-- la función stripe-connect y la atribución de afiliado (users.referred_by_affiliate_id) nunca se copia al negocio desde el cliente.
-- Se anulan solo si el INSERT llega con el rol de la API (authenticated / anon): las funciones SECURITY DEFINER, service_role y las
-- migraciones corren con otro rol y no se tocan; un super-admin que cree un negocio desde la web tampoco.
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
revoke all on function public.businesses_client_insert_guard() from public, anon, authenticated;
grant execute on function public.businesses_client_insert_guard() to service_role;

create or replace trigger trg_businesses_client_insert_guard
  before insert on public.businesses
  for each row execute function public.businesses_client_insert_guard();

-- ═════════════════════════════════════════════════ A2 · DB-5 ═════════════════════════════════════════════════
-- anon tenía SELECT de tabla sobre TODAS las columnas (owner_id, stripe_*, tax_rate, kds_settings, afiliados…) con la política business_visible_to(id).
-- Ahora solo las columnas que leen sin sesión la web pública (/b, /m, /nearby, /c, /t, sitemap) y la app (WebNoVenueScreen: menu_mode, external_menu_url);
-- icon_url por el embed `business:businesses(...)` de la app (posts). Las columnas nuevas de businesses NO se conceden a anon salvo que se añadan aquí.
-- Las políticas RLS de otras tablas que leen businesses.owner_id se ajustan justo debajo (para anon dejarían de funcionar).
revoke select on public.businesses from anon;
grant select (id, slug, name, category, description, cover_url, icon_emoji, icon_url, logo_url, hours, address, subdomain,
              menu_mode, external_menu_url, menu_card_effect, menu_template_id, menu_palette_id, pos_payment_mode,
              status, is_active, updated_at)
  on public.businesses to anon;

-- OJO (descubierto en la prueba local): una política cuyo texto lee businesses.owner_id (p. ej. «menu_items: business owner manage», rol public) SÍ exige el
-- privilegio de columna cuando se evalúa para anon con filas en la tabla → «permission denied for table businesses» en la lectura pública del menú.
-- Todas estas políticas de «dueño» usan auth.uid(): para anon nunca son verdad. Pasan de TO public a TO authenticated (mismo resultado, y anon deja de evaluarlas).
-- Si en producción hubiera una política más de este tipo que no está en la lista, la migración se detiene al final de este bloque con su nombre (no se rompe nada a medias).
do $$
declare
  r record;
  v_left text;
begin
  for r in
    select * from (values
      ('check_ins', 'check_ins: business owner read'), ('disputes', 'disputes: parties read'), ('employees', 'employees: owner/manager read'),
      ('inventory_locations', 'inv_locations owner all'), ('loyalty_points', 'loyalty_points: business owner read'),
      ('menu_categories', 'menu_categories: business owner manage'), ('menu_item_modifier_groups', 'mimg owner all'),
      ('menu_item_photos', 'menu_item_photos: business owner manage'), ('menu_items', 'menu_items: business owner manage'),
      ('modifier_groups', 'modifier_groups owner all'), ('offers', 'offers: business owner manage'), ('order_items', 'order_items: read via order'),
      ('orders', 'orders: business owner read'), ('pinned_messages', 'pinned_messages: business owner manage'), ('pos_printers', 'pos_printers_owner_all'),
      ('purchase_order_settings', 'po_settings owner all'), ('reservation_customers', 'res_customers: business owner read'),
      ('reservation_tables', 'reservation_tables: business owner read'), ('rooms', 'rooms: business owner manage'),
      ('service_calls', 'service_calls: business owner read'), ('stock_by_location', 'sbl owner all'), ('suppliers', 'suppliers owner all'),
      ('table_reservation_log', 'reservation_log: business owner read'), ('trials', 'trials: owner read')
    ) as t(tbl, pol)
  loop
    if exists (select 1 from pg_policies where schemaname = 'public' and tablename = r.tbl and policyname = r.pol) then
      execute format('alter policy %I on public.%I to authenticated', r.pol, r.tbl);
    end if;
  end loop;

  select string_agg(c.relname || ': ' || p.polname, '; ') into v_left
    from pg_policy p join pg_class c on c.oid = p.polrelid
   where c.relnamespace = 'public'::regnamespace and c.relname <> 'businesses'
     and (p.polroles = '{0}'::oid[] or 'anon'::regrole::oid = any (p.polroles))
     and p.polcmd in ('r', '*')
     and pg_get_expr(p.polqual, p.polrelid) ~ '\mbusinesses\M';
  if v_left is not null then
    raise exception '279 A2: policies still readable by anon that read businesses columns directly: %', v_left;
  end if;
end $$;

-- ═════════════════════════════════════════════════ A3 · DB-1 ═════════════════════════════════════════════════
-- «storage: public read public buckets» (SELECT, rol public) dejaba LISTAR avatars, covers, post-media y menu-photos. Un archivo público se sirve
-- por /object/public/… sin pasar por esta política: solo hace falta que el bucket sea public. Si alguno no lo fuera, esta migración se detiene
-- (sus URLs dejarían de funcionar). La política queda restringida a authenticated y a los objetos propios (lo que necesitan upload con upsert
-- —INSERT … RETURNING—, update y remove) y, en menu-photos, a los del negocio del que el usuario es dueño. La app y la web no usan .list ni .download.
do $$
begin
  if exists (select 1 from storage.buckets where id in ('avatars', 'covers', 'post-media', 'menu-photos') and not public) then
    raise exception '279 A3: a bucket among avatars/covers/post-media/menu-photos is not public; its URLs would break. Review before applying.';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'storage: public read public buckets') then
    alter policy "storage: public read public buckets" on storage.objects to authenticated
      using (
        bucket_id = any (array['avatars', 'covers', 'post-media', 'menu-photos'])
        and (
          owner = (select auth.uid())
          or (bucket_id = 'menu-photos' and exists (
                select 1 from public.businesses b
                 where b.id::text = (storage.foldername(objects.name))[1] and b.owner_id = (select auth.uid())))
        )
      );
  else
    create policy "storage: public read public buckets" on storage.objects for select to authenticated
      using (
        bucket_id = any (array['avatars', 'covers', 'post-media', 'menu-photos'])
        and (
          owner = (select auth.uid())
          or (bucket_id = 'menu-photos' and exists (
                select 1 from public.businesses b
                 where b.id::text = (storage.foldername(objects.name))[1] and b.owner_id = (select auth.uid())))
        )
      );
  end if;
end $$;

-- ═════════════════════════════════════════════════ A4 · DB-2 ═════════════════════════════════════════════════
-- La app reporta solo por la RPC report_content (SECURITY DEFINER: arma el snapshot, fija status 'pending' y limita a 20 al día). Un INSERT directo con la
-- sesión del usuario (política «reports_create»: reporter_id = auth.uid()) podía traer status 'resolved', priority 'urgent', resolution, resolved_by,
-- admin_note, evidence… Este trigger solo actúa con el rol de la API (la RPC y service_role no se tocan) y corre ANTES de trg_reports_priority
-- (los triggers BEFORE se ejecutan por orden alfabético: trg_reports_client_sanitize < trg_reports_priority).
create or replace function public.reports_client_sanitize()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') and not public.is_platform_admin() then
    new.status := 'pending';
    new.priority := 'normal';            -- trg_reports_priority la sube sola (child_safety / minor → urgent; threat_violence → high)
    new.resolution := null;
    new.resolved_at := null;
    new.resolved_by := null;
    new.admin_note := null;
    new.evidence := '[]'::jsonb;
    new.evidence_copied_at := null;
    new.snapshot := null;                -- lo arma el servidor en report_content; un INSERT directo no lo necesita
    if (select count(*) from public.reports r where r.reporter_id = new.reporter_id and r.created_at > now() - interval '24 hours') >= 20 then
      raise exception 'report_limit' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.reports_client_sanitize() from public, anon, authenticated;
grant execute on function public.reports_client_sanitize() to service_role;

create or replace trigger trg_reports_client_sanitize
  before insert on public.reports
  for each row execute function public.reports_client_sanitize();

-- ═════════════════════════════════════════════════ A5 · menu_items ═════════════════════════════════════════════════
-- Antes: lectura pública `true` (también productos sin publicar y de locales ocultos). Ahora: local visible (business_visible_to, que ya filtra el
-- modo revisión y los locales cerrados) y producto publicado; dueño, personal del local y super-admin ven todo. La app y el menú público ya
-- filtraban is_published = true en el cliente (mobile/services/menu.ts), así que no cambia lo que ven.
-- Una función SECURITY DEFINER evita que anon necesite EXECUTE sobre is_employee_of_business / is_platform_admin dentro de la política.
create or replace function public.menu_item_visible(p_business_id uuid, p_published boolean)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.business_visible_to(p_business_id)
     and (
       coalesce(p_published, false)
       or exists (select 1 from public.businesses b where b.id = p_business_id and b.owner_id = (select auth.uid()))
       or public.is_employee_of_business(p_business_id)
       or public.is_platform_admin()
     )
$$;
revoke all on function public.menu_item_visible(uuid, boolean) from public;
grant execute on function public.menu_item_visible(uuid, boolean) to anon, authenticated, service_role;

alter policy "menu_items: public read" on public.menu_items
  using (public.menu_item_visible(business_id, is_published));

-- ═════════════════════════════════════════════════ A6 · MOB-2 ═════════════════════════════════════════════════
-- DM: la app guarda en media_url y voice_url la RUTA {conversation_id}/{sender_id}/{archivo} del bucket privado dm-media (services/dms.ts).
-- Sala: foto = URL pública del Storage del proyecto …/storage/v1/object/public/post-media/{uid}/{archivo} (services/storage.ts uploadImage);
--       voz = ruta room/{room_id}/{uid}/{archivo} del bucket voice-notes (services/voiceNotes.ts). Cualquier otra cosa (URL externa, file://, data:,
-- carpeta de otro) se rechaza en el INSERT. Solo con el rol de la API (las funciones definer y service_role no se tocan) y solo en filas nuevas:
-- lo que ya está guardado no se modifica.
create or replace function public.dm_messages_media_source_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_re text := '^' || new.conversation_id::text || '/' || new.sender_id::text || '/[^/?#\\]+$';
begin
  if current_user in ('authenticated', 'anon') then
    if new.media_url is not null and new.media_url !~* v_re then
      raise exception 'dm_media_source_invalid' using errcode = '23514';
    end if;
    if new.voice_url is not null and new.voice_url !~* v_re then
      raise exception 'dm_media_source_invalid' using errcode = '23514';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.dm_messages_media_source_guard() from public, anon, authenticated;
grant execute on function public.dm_messages_media_source_guard() to service_role;

create or replace trigger trg_dm_media_source_guard
  before insert on public.dm_messages
  for each row execute function public.dm_messages_media_source_guard();

create or replace function public.messages_media_source_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_uid  text := lower(coalesce(auth.uid()::text, ''));
  v_host constant text := 'klfsgcfoahdtkojyqspd.supabase.co';
begin
  if new.media_url is null or current_user not in ('authenticated', 'anon')
     or coalesce(current_setting('jchat.trusted_message', true), '') = 'on' then
    return new;
  end if;
  if v_uid <> '' and new.type = 'photo'
     and lower(new.media_url) ~ ('^https://' || replace(v_host, '.', '[.]') || '/storage/v1/object/public/post-media/' || v_uid || '/[^/?#\\]+$') then
    return new;
  end if;
  if v_uid <> '' and new.type = 'voice'
     and lower(new.media_url) ~ ('^room/' || lower(new.room_id::text) || '/' || v_uid || '/[^/?#\\]+$') then
    return new;
  end if;
  raise exception 'message_media_source_invalid' using errcode = '23514';
end;
$$;
revoke all on function public.messages_media_source_guard() from public, anon, authenticated;
grant execute on function public.messages_media_source_guard() to service_role;

create or replace trigger trg_messages_media_source_guard
  before insert on public.messages
  for each row execute function public.messages_media_source_guard();

-- dm_photo_set_verdict: la Edge Function moderate-dm-photo ahora marca 'rejected' una media_url fuera de dm-media llamando sin puntuaciones (p_scores null).
-- Ese rechazo ya no crea el reporte urgente «explicit photo detected» (engañoso): crea uno normal con el motivo real. El camino de SafeSearch
-- (siempre con puntuaciones) queda igual que en producción.
create or replace function public.dm_photo_set_verdict(p_message_id uuid, p_status text, p_scores jsonb default null)
returns void
language plpgsql
security definer
set search_path = 'public'
as $$
declare v_sender uuid; v_conv uuid; v_created timestamptz;
begin
  if p_status not in ('clear', 'blurred', 'rejected') then raise exception 'invalid_status' using errcode = '22023'; end if;
  update public.dm_messages
     set media_moderation = p_status, media_moderated_at = now(), media_moderation_scores = p_scores
   where id = p_message_id and media_moderation = 'pending'
   returning sender_id, conversation_id, created_at into v_sender, v_conv, v_created;
  if not found then return; end if;

  if p_status = 'rejected' and p_scores is null then
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    values (null, v_sender, 'dm_message', p_message_id, 'other',
            'Automatic report: a direct-message image whose source is not the private dm-media bucket was blocked (not an image-content detection).',
            jsonb_build_object('conversation_id', v_conv, 'created_at', v_created, 'cause', 'invalid_media_source'),
            'normal', 'pending');
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (null, 'dm_photo_rejected', 'dm_message', p_message_id, 'invalid media source (not dm-media)');
  elsif p_status = 'rejected' then
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    values (null, v_sender, 'dm_message', p_message_id, 'sexual_content',
            'Automatic report: explicit photo detected in a direct message.',
            jsonb_build_object('conversation_id', v_conv, 'created_at', v_created,
                               'media', 'dm-media (private bucket; no public URL is stored here)', 'scores', p_scores),
            'urgent', 'pending');
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (null, 'dm_photo_rejected', 'dm_message', p_message_id, 'SafeSearch: explicit adult content');
  end if;
end;
$$;

-- ═════════════════════════════════════════════════ A8 · interruptor de pagos ═════════════════════════════════════════════════
-- Decisión de lanzamiento (opción A): sin pagos en la app. Una fila; solo el servicio la lee y la escribe; los clientes preguntan por la RPC.
-- Las Edge Functions payments, guest-pay, guest-tab (cobro), tab-pay y terminal leen payments_enabled con service_role y, si es false o no se puede leer,
-- responden 503 PAYMENTS_DISABLED antes de tocar Stripe. Para encender los pagos: update public.platform_flags set payments_enabled = true;
create table if not exists public.platform_flags (
  id               boolean primary key default true check (id),
  payments_enabled boolean not null default false,
  updated_at       timestamptz not null default now()
);
alter table public.platform_flags enable row level security;
revoke all on public.platform_flags from public, anon, authenticated;
grant select, insert, update on public.platform_flags to service_role;
insert into public.platform_flags (id, payments_enabled) values (true, false) on conflict (id) do nothing;

create or replace function public.platform_payments_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select f.payments_enabled from public.platform_flags f limit 1), false)
$$;
revoke all on function public.platform_payments_enabled() from public;
grant execute on function public.platform_payments_enabled() to anon, authenticated, service_role;
