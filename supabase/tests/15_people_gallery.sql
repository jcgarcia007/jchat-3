-- @apply 291_people_gallery_privacy_table_seat.sql
-- @apply 291_people_gallery_privacy_table_seat.sql
-- Galería de personas (291): privacidad de nombre/mesa, mesa por persona, compatibilidad de room_present_users.
-- La migración se aplica DOS veces dentro de esta transacción con ROLLBACK (idempotencia): las dos líneas de arriba.
-- Los helpers de pg_temp no son ejecutables por el rol authenticated en esta base local (default privileges): se conceden dentro de la transacción.
grant execute on function pg_temp.t_ok(boolean, text, text), pg_temp.t_raises(text, text, text), pg_temp.as_user(uuid), pg_temp.as_service() to public;
do $t$
declare
  biz  constant uuid := pg_temp.seed_venue();                          -- local A (dueño: usuario 1), sala 10000000-…-a1
  room constant uuid := '10000000-0000-4000-8000-0000000000a1';
  biz2 constant uuid := '20000000-0000-4000-8000-000000000001';       -- local B
  room2 constant uuid := '20000000-0000-4000-8000-0000000000a1';
  u2 uuid := pg_temp.seed_user(2);   -- sin privacy_settings (objeto vacío)
  u3 uuid := pg_temp.seed_user(3);   -- oculta nombre, enciende mesa
  u4 uuid := pg_temp.seed_user(4);   -- nombre visible, enciende mesa
  u5 uuid := pg_temp.seed_user(5);   -- expulsado
  u6 uuid := pg_temp.seed_user(6);   -- bloqueado por u2
  u7 uuid := pg_temp.seed_user(7);   -- miembro del grupo de revisión
  u8 uuid := pg_temp.seed_user(8);   -- observador
  tA1 constant uuid := '10000000-0000-4000-8000-0000000000d1';
  tA2 constant uuid := '10000000-0000-4000-8000-0000000000d2';
  tB1 constant uuid := '20000000-0000-4000-8000-0000000000d1';
  r record; v text; n int; v_exp timestamptz;
begin
  set local session_replication_role = replica;
  insert into public.businesses (id, owner_id, name, slug, lat, lng) values (biz2, pg_temp.uid(1), 'Venue B', 'venue-b-sql-test', 41.0, -75.0);
  set local session_replication_role = origin;
  insert into public.rooms (id, business_id, name) values (room2, biz2, 'Main');
  insert into public.tables (id, business_id, label, qr_token) values (tA1, biz, 'VIP', 'tok-a1'), (tA2, biz, 'Bar', 'tok-a2'), (tB1, biz2, 'Terraza', 'tok-b1');
  update public.users set display_name = 'Nombre ' || right(id::text, 1) where id in (u2, u3, u4, u5, u6, u7, u8);
  update public.users set privacy_settings = '{"showNameInVenueGallery":false,"showTableInVenueGallery":true}' where id = u3;
  update public.users set privacy_settings = '{"showTableInVenueGallery":true}' where id = u4;
  insert into public.room_geo_presence (room_id, user_id, expires_at) values
    (room, u2, now() + interval '10 minutes'), (room, u3, now() + interval '10 minutes'), (room, u4, now() + interval '10 minutes'),
    (room, u5, now() + interval '10 minutes'), (room, u6, now() + interval '10 minutes'), (room, u8, now() + interval '10 minutes'),
    (room2, u2, now() + interval '10 minutes');
  insert into public.bans (business_id, user_id, banned_by) values (biz, u5, pg_temp.uid(1));
  insert into public.blocks (blocker_id, blocked_id) values (u2, u6);

  -- ── set_my_table ──
  perform pg_temp.as_user(u3);
  perform pg_temp.t_ok(public.set_my_table('tok-a1') = 'VIP', 'set_my_table devuelve la etiqueta');
  perform pg_temp.t_raises($$select public.set_my_table('no-existe')$$, 'invalid_qr', 'token inválido -> invalid_qr');
  perform pg_temp.t_raises($$select public.set_my_table('')$$, 'invalid_qr', 'token vacío -> invalid_qr');
  perform pg_temp.t_raises($$select public.set_my_table('tok-b1')$$, 'not_present', 'sin presencia en ese local -> not_present');
  perform pg_temp.as_service();
  update public.tables set is_active = false where id = tA2;
  perform pg_temp.as_user(u3);
  perform pg_temp.t_raises($$select public.set_my_table('tok-a2')$$, 'invalid_qr', 'mesa desactivada -> invalid_qr');
  perform pg_temp.as_service();
  update public.tables set is_active = true where id = tA2;
  perform pg_temp.as_user(u4);
  perform pg_temp.t_ok(public.set_my_table('tok-a2') = 'Bar', 'u4 se sienta en Bar');
  perform pg_temp.t_ok(public.set_my_table('tok-a2') = 'Bar', 'dos veces seguidas con la misma mesa');
  perform public.set_my_table('tok-a1'); perform public.set_my_table('tok-a2');
  perform pg_temp.as_service();
  perform pg_temp.t_ok((select count(*) from public.venue_table_seats where user_id = u4) = 1 and (select t.label from public.venue_table_seats s join public.tables t on t.id = s.table_id where s.user_id = u4) = 'Bar', 'dos mesas seguidas: una fila, gana la última');
  select expires_at into v_exp from public.venue_table_seats where user_id = u4;
  perform pg_temp.t_ok(v_exp <= now() + interval '12 hours 1 minute' and v_exp > now(), 'caduca con tope de 12 h');
  perform pg_temp.t_raises($$select public.set_my_table('tok-a1')$$, 'auth_required', 'sin sesión -> auth_required');

  -- ── permisos ──
  perform pg_temp.as_user(u8);
  perform pg_temp.t_raises($$select * from public.venue_table_seats$$, 'permission denied', 'authenticated no lee la tabla de mesas');
  perform pg_temp.t_raises($$insert into public.venue_table_seats values (gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), now(), now())$$, 'permission denied', 'authenticated no escribe la tabla');
  perform pg_temp.as_service();
  set local role anon;
  perform pg_temp.t_raises($$select * from public.room_present_people('10000000-0000-4000-8000-0000000000a1')$$, 'permission denied', 'anon sin EXECUTE en room_present_people');
  perform pg_temp.t_raises($$select public.set_my_table('tok-a1')$$, 'permission denied', 'anon sin EXECUTE en set_my_table');
  reset role;

  -- ── lista vista por el observador u8 ──
  perform pg_temp.as_user(u8);
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room) where id = u5) = 0, 'expulsado no sale');
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room)) = 5, 'u8 ve a u2, u3, u4, u6 y a sí mismo (u5 expulsado no)' , (select count(*)::text from public.room_present_people(room)));
  select display_name into v from public.room_present_people(room) where id = u3;
  perform pg_temp.t_ok(v is null, 'u3 oculta el nombre: display_name NULL', coalesce(v, 'NULL'));
  select username into v from public.room_present_people(room) where id = u3;
  perform pg_temp.t_ok(v is null, 'u3 oculta el nombre: username NULL');
  select table_label into v from public.room_present_people(room) where id = u3;
  perform pg_temp.t_ok(v = 'VIP', 'u3 enciende mesa: ve VIP', coalesce(v, 'NULL'));
  select display_name into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v = 'Nombre 4', 'u4 nombre visible por defecto (clave ausente)', coalesce(v, 'NULL'));
  select table_label into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v = 'Bar', 'u4 mesa Bar', coalesce(v, 'NULL'));
  select display_name into v from public.room_present_people(room) where id = u2;
  perform pg_temp.t_ok(v = 'Nombre 2', 'privacy_settings vacío: nombre visible');
  select table_label into v from public.room_present_people(room) where id = u2;
  perform pg_temp.t_ok(v is null, 'privacy_settings vacío: mesa oculta');
  -- u2 se sienta pero NO activó la mesa: sigue oculta
  perform pg_temp.as_user(u2);
  perform public.set_my_table('tok-a1');
  perform pg_temp.as_user(u8);
  select table_label into v from public.room_present_people(room) where id = u2;
  perform pg_temp.t_ok(v is null, 'tiene mesa guardada pero showTable no activado: NULL');
  -- quien llama ve siempre lo suyo
  perform pg_temp.as_user(u2);
  select table_label into v from public.room_present_people(room) where id = u2;
  perform pg_temp.t_ok(v = 'VIP', 'quien llama ve su propia mesa aunque no la comparta');
  perform pg_temp.as_service();
  update public.users set privacy_settings = '{"showNameInVenueGallery":false}' where id = u2;
  perform pg_temp.as_user(u2);
  select display_name into v from public.room_present_people(room) where id = u2;
  perform pg_temp.t_ok(v = 'Nombre 2', 'quien llama ve su propio nombre aunque lo oculte');
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room) where id = u6) = 0, 'bloqueado por mí no sale');
  perform pg_temp.as_user(u6);
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room) where id = u2) = 0, 'quien me bloqueó no sale (ambos sentidos)');
  perform pg_temp.as_service();
  update public.users set privacy_settings = '{}' where id = u2;

  -- ── mesa de otro local / borrada / desactivada / caducada ──
  perform pg_temp.as_service();
  insert into public.room_geo_presence (room_id, user_id, expires_at) values (room2, u4, now() + interval '10 minutes');
  perform pg_temp.as_user(u4);
  perform public.set_my_table('tok-b1');                                 -- ahora u4 está en Terraza (local B); su fila de local A sigue
  perform pg_temp.as_user(u8);
  select table_label into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v = 'Bar', 'la mesa del local B no se mezcla en el local A', coalesce(v, 'NULL'));
  perform pg_temp.as_service();
  update public.venue_table_seats set table_id = tA2 where user_id = u4 and business_id = biz;
  update public.tables set is_active = false where id = tA2;
  perform pg_temp.as_user(u8);
  select table_label into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v is null, 'mesa desactivada no sale');
  perform pg_temp.as_service();
  update public.tables set is_active = true where id = tA2;
  update public.venue_table_seats set expires_at = now() - interval '1 second' where user_id = u4 and business_id = biz;
  perform pg_temp.as_user(u8);
  select table_label into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v is null, 'mesa caducada no sale');
  perform pg_temp.as_service();
  update public.venue_table_seats set expires_at = now() + interval '1 hour' where user_id = u4 and business_id = biz;
  delete from public.tables where id = tA2;
  perform pg_temp.t_ok((select count(*) from public.venue_table_seats where table_id = tA2) = 0, 'mesa borrada borra la fila (cascade)');
  perform pg_temp.as_user(u8);
  select table_label into v from public.room_present_people(room) where id = u4;
  perform pg_temp.t_ok(v is null, 'mesa borrada no sale');

  -- ── clear_my_table y borrado de cuenta ──
  perform pg_temp.as_user(u3);
  perform public.clear_my_table(biz);
  perform pg_temp.as_service();
  perform pg_temp.t_ok((select count(*) from public.venue_table_seats where user_id = u3) = 0, 'clear_my_table borra mi fila');
  perform pg_temp.as_user(u2);
  perform public.clear_my_table(biz);
  perform pg_temp.as_service();
  perform pg_temp.t_ok((select count(*) from public.venue_table_seats where user_id = u2 and business_id = biz) = 0, 'clear de otra persona no la toca / la mía sí se borra');
  perform pg_temp.as_user(u2);
  perform public.set_my_table('tok-a1');
  perform pg_temp.as_service();
  delete from auth.users where id = u2;
  perform pg_temp.t_ok((select count(*) from public.venue_table_seats where user_id = u2) = 0, 'borrar la cuenta borra la fila (cascade)');

  -- ── room_present_users (build 20) ──
  perform pg_temp.as_user(u8);
  perform pg_temp.t_ok((select count(*) from public.room_present_users(room)) = (select count(*) from public.room_present_people(room)), 'room_present_users devuelve las mismas personas');
  select display_name || '|' || username into v from public.room_present_users(room) where id = u3;
  perform pg_temp.t_ok(v = '|', 'room_present_users: nombre y usuario vacíos si lo ocultó', v);
  select display_name into v from public.room_present_users(room) where id = u4;
  perform pg_temp.t_ok(v = 'Nombre 4', 'room_present_users: nombre normal si no lo ocultó');
  perform pg_temp.t_ok((select pg_get_function_result('public.room_present_users(uuid)'::regprocedure)) = 'TABLE(id uuid, username text, display_name text, avatar_url text)', 'room_present_users conserva firma y columnas');

  -- ── grupo de revisión ──
  perform pg_temp.as_service();
  insert into public.room_geo_presence (room_id, user_id, expires_at) values (room, u7, now() + interval '10 minutes');
  insert into public.review_group_members (user_id, kind) values (u7, 'reviewer');
  perform pg_temp.as_user(u8);
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room) where id = u7) = 0, 'miembro de revisión en local normal no sale (como la 289)');
  perform pg_temp.as_service();
  insert into public.review_group_businesses (business_id) values (biz);
  perform pg_temp.as_user(u8);
  perform pg_temp.t_ok((select count(*) from public.room_present_people(room) where id = u7) = 1, 'miembro de revisión en local del grupo sí sale');
  -- modo revisión: el miembro sin presencia entra por el bypass y entonces set_my_table funciona
  perform pg_temp.as_service();
  delete from public.room_geo_presence where user_id = u7;
  perform pg_temp.as_user(u7);
  perform pg_temp.t_raises($$select public.set_my_table('tok-a1')$$, 'not_present', 'revisor sin presencia y modo apagado -> not_present (falla en silencio en la app)');
  perform pg_temp.as_service();
  update public.review_mode set enabled_until = now() + interval '1 day' where id;
  perform pg_temp.as_user(u7);
  perform public.check_geofence_and_join_room(room, 0, 0);
  perform pg_temp.t_ok((select count(*) from public.room_geo_presence where user_id = u7) >= 1, 'modo revisión: check_geofence crea presencia al miembro', (select count(*)::text from public.room_geo_presence where user_id = u7));
  perform pg_temp.t_ok((select public.set_my_table('tok-a1')) = 'VIP', 'modo revisión: con presencia por bypass set_my_table funciona');
end
$t$;
