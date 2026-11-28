-- ROLLBACK de 279_security_h_payments_switch (destructivo: borra la tabla platform_flags, los triggers y las funciones nuevas). Juan lo aplica a mano en el SQL Editor.
-- Devuelve producción al estado del 2026-11-28 tras la 278: anon vuelve a leer todas las columnas de businesses, los buckets públicos se pueden listar,
-- menu_items vuelve a ser de lectura pública total, y se quitan las guardas de insert (businesses, reports, dm_messages, messages).
-- Si el rollback deja las Edge Functions con interruptor desplegadas, responderán PAYMENTS_DISABLED (fallan cerradas sin platform_flags): desplegar antes las versiones anteriores
-- o volver a crear la tabla con payments_enabled = true.

-- A8
drop function if exists public.platform_payments_enabled();
drop table if exists public.platform_flags;

-- A6 (dm_photo_set_verdict vuelve al cuerpo de producción, con el reporte «explicit photo detected» en cualquier rechazo)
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

  if p_status = 'rejected' then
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
drop trigger if exists trg_messages_media_source_guard on public.messages;
drop function if exists public.messages_media_source_guard();
drop trigger if exists trg_dm_media_source_guard on public.dm_messages;
drop function if exists public.dm_messages_media_source_guard();

-- A5
alter policy "menu_items: public read" on public.menu_items using (true);
drop function if exists public.menu_item_visible(uuid, boolean);

-- A4
drop trigger if exists trg_reports_client_sanitize on public.reports;
drop function if exists public.reports_client_sanitize();

-- A3 (la política vuelve a ser la de producción: SELECT para todos los roles sobre los cuatro buckets)
alter policy "storage: public read public buckets" on storage.objects to public
  using (bucket_id = any (array['avatars', 'covers', 'post-media', 'menu-photos']));

-- A2 (las 24 políticas de «dueño» vuelven a TO public; anon recupera el SELECT de tabla)
do $$
declare r record;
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
      execute format('alter policy %I on public.%I to public', r.pol, r.tbl);
    end if;
  end loop;
end $$;
grant select on public.businesses to anon;

-- A1
drop trigger if exists trg_businesses_client_insert_guard on public.businesses;
drop function if exists public.businesses_client_insert_guard();
