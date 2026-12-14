#!/usr/bin/env bash
# Prueba LOCAL de la migración 301 (nombre por local: nombre, usuario o apodo). TODO en UNA transacción que termina en ROLLBACK.
# Aplica 298-301 dentro de ella. Solo contra el contenedor local.   bash supabase/scripts/test_301_local.sh
# La carrera con dos sesiones de verdad está al final (usa dos conexiones y limpia lo que siembra).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
S="$ROOT/supabase/migrations"
M="$S/301_venue_identities.sql"
R="$ROOT/supabase/rollbacks/301_venue_identities_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat "$S/298_table_visibility.sql" "$S/299_table_room_people.sql" "$S/300_table_off_sticks_and_views_2min.sql"
cat <<'SQL'
-- 1 dueño · 2 empleado · 3 admin · 4 cliente que mira · 5 A (apodo) · 6 B (@usuario) · 7 C (nombre) · 8 nombre oculto antiguo
-- 9 segundo en pedir el mismo apodo · 10 nunca presente · 11 match que ya se fue · 12 autor de hace 30 h · 13 mensaje fijado
select pg_temp.seed_user(n) from generate_series(1, 14) n;
create function pg_temp.biz() returns uuid language sql as $$ select 'e3010000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.biz2() returns uuid language sql as $$ select 'e3010000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e3010000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'La Cantina Ñandú', 't301', 40.0, -74.0, 100, true),
 (pg_temp.biz2(), pg_temp.uid(10), 'Otro Local', 't301-b', 40.0, -74.0, 100, true);
insert into public.employees (business_id, user_id, role, status) values (pg_temp.biz(), pg_temp.uid(2), 'waiter', 'active');
update public.users set role = 'super_admin' where id = pg_temp.uid(3);
update public.users u set display_name = 'Real ' || v.n, username = 'handle' || v.n from (select generate_series(1, 14) n) v where u.id = pg_temp.uid(v.n);
update public.users set privacy_settings = '{"showNameInVenueGallery":false}' where id = pg_temp.uid(8);
set local session_replication_role = origin;
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.biz(), 'Main', true), (pg_temp.i(201), pg_temp.biz2(), 'Main', true);
insert into public.tables (id, business_id, label, qr_token, short_code) values (pg_temp.i(301), pg_temp.biz(), 'Table 1', 't301-qr-1', 't3b2');

create function pg_temp.enter(p_user int, p_biz_room int default 101) returns void language sql as $$
  insert into public.room_geo_presence (room_id, user_id, expires_at) values (pg_temp.i(p_biz_room), pg_temp.uid(p_user), now() + interval '10 minutes')
  on conflict (room_id, user_id) do update set expires_at = excluded.expires_at $$;
create function pg_temp.leave_(p_user int) returns void language sql as $$ delete from public.room_geo_presence where user_id = pg_temp.uid(p_user) $$;
create function pg_temp.setn(p_user int, p_mode text, p_nick text default null, p_biz uuid default pg_temp.biz()) returns text language plpgsql as $$
declare v text; d text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin v := 'OK ' || (public.set_venue_identity(p_biz, p_mode, p_nick)->>'display_name');
  exception when others then get stacked diagnostics d = pg_exception_detail; v := sqlerrm || coalesce(nullif(' ' || d, ' '), ''); end;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.mine(p_user int) returns jsonb language plpgsql as $$
declare v jsonb;
begin perform pg_temp.as_user(pg_temp.uid(p_user)); v := public.my_venue_identity(pg_temp.biz()); perform pg_temp.as_service(); return v; end $$;
-- «nombre|usuario» de una persona según quien mira, por la lista de presentes y por venue_names
create function pg_temp.list(p_viewer int, p_of int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce(p.display_name, '-') || '|' || coalesce(p.username, '-') into v from public.room_present_people(pg_temp.i(101)) p where p.id = pg_temp.uid(p_of);
  perform pg_temp.as_service();
  return coalesce(v, 'ausente');
end $$;
create function pg_temp.names(p_viewer int, p_of int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce(n.display_name, '-') || '|' || coalesce(n.username, '-') into v from public.venue_names(pg_temp.biz(), array[pg_temp.uid(p_of)]) n;
  perform pg_temp.as_service();
  return coalesce(v, 'nada');
end $$;
create function pg_temp.staffnames(p_viewer int, p_of int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  begin select n.display_name || '|' || coalesce(n.username, '-') into v from public.venue_staff_names(pg_temp.biz(), array[pg_temp.uid(p_of)]) n;
  exception when others then v := sqlerrm; end;
  perform pg_temp.as_service();
  return coalesce(v, 'nada');
end $$;
grant execute on function pg_temp.i(integer), pg_temp.biz(), pg_temp.biz2(), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text) to anon, authenticated;
SQL
cat "$M"
cat <<'SQL'
select pg_temp.enter(n) from unnest(array[2,4,5,6,7,8]) n;
-- (a) validaciones, una por una (persona 5)
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', null) = 'nickname_empty', 'a1 · sin apodo', pg_temp.setn(5, 'nickname', null));
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', '   ') = 'nickname_empty', 'a2 · solo espacios', pg_temp.setn(5, 'nickname', '   '));
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', E'\u200b\u200b\u3164') = 'nickname_empty', 'a3 · solo símbolos invisibles', pg_temp.setn(5, 'nickname', E'\u200b\u3164'));
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', repeat('a', 21)) = 'nickname_not_allowed', 'a4 · más de 20');
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', E'Ana\nB') = 'nickname_not_allowed' and pg_temp.setn(5, 'nickname', E'Ana\n') = 'nickname_not_allowed', 'a5 · saltos de línea');
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'yo@casa') = 'nickname_not_allowed' and pg_temp.setn(5, 'nickname', 'yo＠casa') = 'nickname_not_allowed', 'a6 · con @ (también la ancha)');
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', E'Ana\u202eolle') = 'nickname_not_allowed', 'a7 · marcas que invierten el texto');
select pg_temp.t_ok((select bool_and(pg_temp.setn(5, 'nickname', w) = 'nickname_not_allowed') from unnest(array['admin','El STAFF','J-Chat','Soporte','sup.port','moderadór','MODERATOR','Dueño','d u e n o','the owner','аdmin','4dm1n']) w), 'a8 · palabras reservadas, con acentos, separadores, mayúsculas y letras parecidas',
  (select string_agg(w || ' => ' || pg_temp.setn(5, 'nickname', w), ', ') from unnest(array['admin','El STAFF','J-Chat','Soporte','sup.port','moderadór','MODERATOR','Dueño','d u e n o','the owner','аdmin','4dm1n']) w));
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'cantina ñandu') = 'nickname_not_allowed' and pg_temp.setn(5, 'nickname', 'La-Cantina_Ñandú') = 'nickname_not_allowed', 'a9 · contiene el nombre del local (con o sin «La»)',
  pg_temp.setn(5, 'nickname', 'cantina ñandu'));
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'hijo de puta') = 'nickname_not_allowed', 'a10 · filtro de texto (259)');
select pg_temp.t_ok(pg_temp.setn(5, 'other', 'x') = 'invalid_mode', 'a11 · modo desconocido');
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', '  El   Zorro ') = 'OK El Zorro', 'a12 · se guarda recortado y con un solo espacio', pg_temp.setn(5, 'nickname', '  El   Zorro '));
select pg_temp.t_ok(pg_temp.setn(6, 'username') = 'OK @handle6', 'a13 · modo usuario');
select pg_temp.t_ok(pg_temp.setn(7, 'name') = 'OK Real 7', 'a14 · modo nombre');

-- (b) límite de 10 minutos
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'Otro') = 'nickname_too_soon 10', 'b1 · otro apodo enseguida: demasiado pronto, con los minutos', pg_temp.setn(5, 'nickname', 'Otro'));
select pg_temp.t_ok(pg_temp.setn(5, 'name') = 'OK Real 5' and pg_temp.setn(5, 'nickname') = 'OK El Zorro', 'b2 · cambiar de modo y volver con el mismo apodo no está limitado');
update public.venue_identities set nickname_changed_at = now() - interval '7 minutes 30 seconds' where user_id = pg_temp.uid(5);
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'Otro') = 'nickname_too_soon 3', 'b3 · quedan 3 (redondeo arriba)', pg_temp.setn(5, 'nickname', 'Otro'));
update public.venue_identities set nickname_changed_at = now() - interval '11 minutes' where user_id = pg_temp.uid(5);
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'El Zorro Gris') = 'OK El Zorro Gris', 'b4 · pasados 10 minutos');

-- (c) visibilidad del @ según quién mira
select pg_temp.t_ok(pg_temp.list(4, 5) = 'El Zorro Gris|-', 'c1 · cliente: apodo, sin @', pg_temp.list(4, 5));
select pg_temp.t_ok(pg_temp.names(4, 5) = 'El Zorro Gris|-', 'c2 · cliente (venue_names): apodo, sin @', pg_temp.names(4, 5));
select pg_temp.t_ok(pg_temp.list(5, 5) = 'El Zorro Gris|handle5' and pg_temp.names(5, 5) = 'El Zorro Gris|handle5', 'c3 · la propia persona ve su @', pg_temp.list(5, 5));
select pg_temp.t_ok(pg_temp.names(1, 5) = 'El Zorro Gris|handle5', 'c4 · dueño', pg_temp.names(1, 5));
select pg_temp.t_ok(pg_temp.list(2, 5) = 'El Zorro Gris|handle5' and pg_temp.names(2, 5) = 'El Zorro Gris|handle5', 'c5 · personal', pg_temp.list(2, 5));
select pg_temp.t_ok(pg_temp.names(3, 5) = 'El Zorro Gris|handle5', 'c6 · admin de la plataforma', pg_temp.names(3, 5));
select pg_temp.t_ok(pg_temp.list(4, 6) = '@handle6|handle6' and pg_temp.list(4, 7) = 'Real 7|handle7', 'c7 · usuario y nombre', pg_temp.list(4, 6) || ' / ' || pg_temp.list(4, 7));
select pg_temp.t_ok(pg_temp.list(4, 8) = '-|-' and pg_temp.list(8, 8) = 'Real 8|handle8', 'c8 · nombre oculto antiguo sin elección: en la lista, como hoy', pg_temp.list(4, 8));
select pg_temp.t_ok(pg_temp.names(4, 8) = 'Real 8|handle8', 'c9 · y en las burbujas, como hoy', pg_temp.names(4, 8));
select pg_temp.t_ok((pg_temp.mine(8)->>'legacy_hidden')::boolean and not (pg_temp.mine(8)->>'chosen')::boolean and pg_temp.mine(8)->>'display_name' is null, 'c10 · my_venue_identity avisa del ajuste antiguo', pg_temp.mine(8)::text);
select pg_temp.t_ok(pg_temp.setn(8, 'name') = 'OK Real 8' and pg_temp.list(4, 8) = 'Real 8|handle8', 'c11 · al elegir en la hoja se ve', pg_temp.list(4, 8));

-- (d) el apodo en Match, regalos y reportes
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.as_service();
select pg_temp.t_ok((public.match_card(pg_temp.uid(4), pg_temp.uid(5), pg_temp.biz()) ->> 'display_name') = 'El Zorro Gris', 'd1 · match_card: apodo');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.uid(4))::text, true), set_config('request.jwt.claim.sub', pg_temp.uid(4)::text, true);
select pg_temp.t_ok(public.match_card(pg_temp.uid(4), pg_temp.uid(5), pg_temp.biz()) ->> 'username' is null, 'd2 · match_card: sin @ para un cliente');
insert into public.gift_offers (id, business_id, from_user_id, to_user_id, items, subtotal_cents, tax_cents, total_cents, status, expires_at)
 values (pg_temp.i(401), pg_temp.biz(), pg_temp.uid(5), pg_temp.uid(4), '[{"qty":1,"name":"x","price_cents":1}]', 1, 0, 1, 'held', now() + interval '1 hour');
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok(public.gift_offer_view(pg_temp.i(401))->'from'->>'name' = 'El Zorro Gris' and public.gift_offer_view(pg_temp.i(401))->'to'->>'name' = 'Real 4', 'd3 · oferta de regalo: nombre del local');
select pg_temp.as_service();
insert into public.messages (id, room_id, user_id, body) values (pg_temp.i(501), pg_temp.i(101), pg_temp.uid(5), 'hola');
create temp table t_rep (id uuid) on commit drop; grant all on t_rep to public;
select pg_temp.as_user(pg_temp.uid(4));
insert into t_rep select public.report_content('message', pg_temp.i(501), 'spam');
insert into t_rep select public.report_content('user', pg_temp.uid(6), 'spam');
insert into t_rep select public.report_content('user', pg_temp.uid(10), 'spam');
select pg_temp.as_service();
select pg_temp.t_ok((select reported_user_id = pg_temp.uid(5) and snapshot->'venue'->>'nickname' = 'El Zorro Gris' and snapshot->'venue'->>'mode' = 'nickname' and snapshot->'venue'->>'business_id' = pg_temp.biz()::text
  from public.reports where content_id = pg_temp.i(501) and reporter_id = pg_temp.uid(4)), 'd4 · reporte de mensaje: cuenta real y apodo/modo en el snapshot');
select pg_temp.t_ok((select snapshot->'venue'->>'mode' = 'username' and business_id is null from public.reports where reported_user_id = pg_temp.uid(6) and content_type = 'user'), 'd5 · reporte de persona estando los dos en el local: se anota el local (deducido), sin cambiar business_id');
select pg_temp.t_ok((select snapshot->'venue' is null from public.reports where reported_user_id = pg_temp.uid(10) and content_type = 'user'), 'd6 · si no coinciden en un local, no se anota nada');

-- (e) venue_names no es un buscador
insert into public.messages (id, room_id, user_id, body, created_at) values (pg_temp.i(502), pg_temp.i(101), pg_temp.uid(12), 'viejo', now() - interval '30 hours'),
  (pg_temp.i(503), pg_temp.i(101), pg_temp.uid(13), 'fijado', now() - interval '30 hours'), (pg_temp.i(504), pg_temp.i(101), pg_temp.uid(14), 'reciente', now() - interval '2 hours');
insert into public.pinned_messages (room_id, message_id, pinned_by) values (pg_temp.i(101), pg_temp.i(503), pg_temp.uid(1));
select pg_temp.t_ok(pg_temp.names(4, 10) = 'nada', 'e1 · alguien que no está ni ha escrito: nada', pg_temp.names(4, 10));
select pg_temp.t_ok(pg_temp.names(4, 12) = 'nada', 'e2 · mensaje de hace 30 h sin fijar: nada', pg_temp.names(4, 12));
select pg_temp.t_ok(pg_temp.names(4, 13) = 'Real 13|handle13', 'e3 · autor de un mensaje fijado', pg_temp.names(4, 13));
select pg_temp.t_ok(pg_temp.names(4, 14) = 'Real 14|handle14', 'e4 · autor de las últimas 24 h', pg_temp.names(4, 14));
select pg_temp.t_ok(pg_temp.names(10, 5) = 'nada', 'e5 · quien no está en el local no ve nada', pg_temp.names(10, 5));
insert into public.match_swipes (business_id, swiper_id, target_id, action) values (pg_temp.biz(), pg_temp.uid(11), pg_temp.uid(4), 'like');
select pg_temp.t_ok(pg_temp.names(4, 11) = 'nada', 'e6 · un like que aún no te han contado no sirve para sacar el nombre', pg_temp.names(4, 11));
update public.match_swipes set action = 'pass' where swiper_id = pg_temp.uid(11);
select pg_temp.t_ok(pg_temp.names(4, 11) = 'nada', 'e6b · tampoco un «pass»', pg_temp.names(4, 11));
update public.match_swipes set action = 'super' where swiper_id = pg_temp.uid(11);
select pg_temp.t_ok(pg_temp.names(4, 11) = 'Real 11|handle11', 'e6c · súper like recibido (se enseña en el mazo): sí', pg_temp.names(4, 11));
insert into public.match_swipes (business_id, swiper_id, target_id, action) values (pg_temp.biz(), pg_temp.uid(4), pg_temp.uid(10), 'pass');
select pg_temp.t_ok(pg_temp.names(4, 10) = 'Real 10|handle10', 'e6d · a quien tú ya viste y pasaste: sí', pg_temp.names(4, 10));
delete from public.match_swipes where swiper_id = pg_temp.uid(4);
select pg_temp.t_ok(pg_temp.names(7, 11) = 'nada', 'e7 · pero no para terceros', pg_temp.names(7, 11));
insert into public.dm_conversations (id, user_a, user_b, ephemeral_business_id) values (pg_temp.i(601), least(pg_temp.uid(5), pg_temp.uid(10)), greatest(pg_temp.uid(5), pg_temp.uid(10)), pg_temp.biz());
select pg_temp.t_ok(pg_temp.names(10, 5) = 'El Zorro Gris|-', 'e8 · chat de Match efímero: nombre del local aunque ya no esté dentro', pg_temp.names(10, 5));
insert into public.notifications (user_id, type, payload) values (pg_temp.uid(4), 'match_like', jsonb_build_object('business_id', pg_temp.biz(), 'from_user_id', pg_temp.uid(12)));
select pg_temp.t_ok(pg_temp.names(4, 12) = 'Real 12|handle12' and pg_temp.names(7, 12) = 'nada', 'e8b · quien sale en tus notificaciones del local, solo para ti', pg_temp.names(4, 12));
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_raises($q$select * from public.venue_names(pg_temp.biz(), array(select gen_random_uuid() from generate_series(1, 201)))$q$, 'too_many_ids', 'e9 · más de 200 ids');
select pg_temp.as_service();
select pg_temp.t_ok(pg_temp.staffnames(1, 12) = 'Real 12|handle12' and pg_temp.staffnames(2, 5) = 'El Zorro Gris|handle5', 'e10 · panel (personal): sin ventana de 24 h');
select pg_temp.t_ok(pg_temp.staffnames(4, 5) = 'not_staff', 'e11 · un cliente no puede usar la del panel', pg_temp.staffnames(4, 5));

-- (e2) presentes ocultos: incógnito y bloqueos no se pueden sondear
set local session_replication_role = replica;
update public.users set is_incognito = true where id = pg_temp.uid(7);
set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.names(4, 7) = 'nada', 'e12 · en incógnito sin mensajes: nada', pg_temp.names(4, 7));
set local session_replication_role = replica;
update public.users set is_incognito = false where id = pg_temp.uid(7);
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.uid(7), pg_temp.uid(4));
set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.names(4, 7) = 'nada', 'e13 · quien te bloqueó: nada', pg_temp.names(4, 7));
delete from public.blocks where blocker_id = pg_temp.uid(7);

-- (e3) reportar una reseña (293) sigue funcionando
set local session_replication_role = replica;
insert into public.reviews (id, business_id, user_id, rating, body) values (pg_temp.i(701), pg_temp.biz(), pg_temp.uid(14), 1, 'mala');
set local session_replication_role = origin;
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok(public.report_content('review', pg_temp.i(701), 'spam') is not null, 'e14 · reporte de reseña (293)');
select pg_temp.as_service();

-- (e4) letras parecidas e invisibles; el apodo del dueño o del personal queda reservado aunque no estén
select pg_temp.enter(14);
select pg_temp.t_ok(pg_temp.setn(1, 'nickname', 'Max') = 'OK Max', 'e15 · el dueño, fuera del local, elige «Max»', pg_temp.setn(1, 'nickname', 'Max'));
select pg_temp.t_ok((select bool_and(pg_temp.setn(14, 'nickname', w) = 'nickname_taken') from unnest(array['Max', U&'\041CAX', U&'Ma\17B5x', U&'Max\180B', U&'Max\+0E0020']) w),
  'e16 · nadie puede copiar «Max» (ausente), tampoco con cirílicas ni invisibles',
  (select string_agg(pg_temp.setn(14, 'nickname', w), ', ') from unnest(array['Max', U&'\041CAX', U&'Ma\17B5x', U&'Max\180B', U&'Max\+0E0020']) w));
select pg_temp.t_ok(pg_temp.setn(14, 'nickname', U&'ad\043Cin') = 'nickname_not_allowed', 'e17 · «admin» con una м cirílica', pg_temp.setn(14, 'nickname', U&'ad\043Cin'));
delete from public.venue_identities where user_id in (pg_temp.uid(1), pg_temp.uid(14));
select pg_temp.leave_(14);

-- (f) unicidad
select pg_temp.enter(9);
select pg_temp.t_ok(pg_temp.setn(9, 'nickname', 'el zórro GRIS') = 'nickname_taken', 'f1 · repetido entre presentes, sin contar mayúsculas ni acentos', pg_temp.setn(9, 'nickname', 'el zórro GRIS'));
select pg_temp.t_ok(pg_temp.setn(9, 'nickname', 'el.zorro-gris') = 'nickname_taken', 'f2 · ni separadores');
select pg_temp.leave_(5);
select pg_temp.t_ok(pg_temp.setn(9, 'nickname', 'El Zorro Gris') = 'OK El Zorro Gris', 'f3 · si la otra persona no está, se puede');
select pg_temp.enter(5);
select pg_temp.t_ok((pg_temp.mine(5)->>'clash')::boolean and pg_temp.mine(5)->>'display_name' = 'Real 5' and pg_temp.list(4, 5) = 'Real 5|handle5', 'f4 · al volver con choque: se avisa y mientras tanto se ve con su nombre', pg_temp.mine(5)::text);
select pg_temp.t_ok(pg_temp.list(4, 9) = 'El Zorro Gris|-', 'f5 · quien ya estaba conserva el apodo');
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'El Lince') = 'OK El Lince', 'f6 · con choque se puede cambiar sin esperar 10 minutos', pg_temp.mine(5)::text);
select pg_temp.t_ok(not (pg_temp.mine(5)->>'clash')::boolean, 'f7 · choque resuelto');
-- renovar la presencia no es «volver a entrar»
update public.room_geo_presence set expires_at = now() + interval '10 minutes' where user_id = pg_temp.uid(5);
select pg_temp.t_ok(not (pg_temp.mine(5)->>'clash')::boolean, 'f8 · renovar la presencia no cambia nada');
-- el mismo apodo en otro local no molesta
select pg_temp.enter(7, 201);
select pg_temp.t_ok(pg_temp.setn(7, 'nickname', 'El Lince', pg_temp.biz2()) = 'OK El Lince', 'f9 · es por local');
-- caducada y renovada SÍ es volver a entrar
update public.room_geo_presence set expires_at = now() - interval '1 minute' where user_id = pg_temp.uid(9);
update public.venue_identities set nickname_changed_at = now() - interval '20 minutes' where user_id = pg_temp.uid(5);
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'El Zorro Gris') = 'OK El Zorro Gris', 'f10 · quien tenía el apodo ya no está', pg_temp.mine(5)::text);
update public.room_geo_presence set expires_at = now() + interval '10 minutes' where user_id = pg_temp.uid(9);
select pg_temp.t_ok((pg_temp.mine(9)->>'clash')::boolean and not (pg_temp.mine(5)->>'clash')::boolean, 'f11 · presencia caducada y renovada: se vuelve a comprobar');

-- (g) subchat de mesa, push y permisos
set local session_replication_role = replica;
update public.users set settings = jsonb_build_object('tableDisclosureSeenAt', now()) where id = pg_temp.uid(5);
set local session_replication_role = origin;
insert into public.venue_table_seats (user_id, business_id, table_id, expires_at) values (pg_temp.uid(5), pg_temp.biz(), pg_temp.i(301), now() + interval '2 hours');
insert into public.rooms (id, business_id, name, parent_room_id) values (pg_temp.i(102), pg_temp.biz(), 'Table 1', pg_temp.i(101));
update public.tables set room_id = pg_temp.i(102) where id = pg_temp.i(301);
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok((select display_name = 'El Zorro Gris' and username is null from public.room_people_tables(pg_temp.i(102)) where id = pg_temp.uid(5)), 'g1 · room_people_tables: apodo sin @');
select pg_temp.t_ok((select display_name = 'El Zorro Gris' and username = '' from public.room_present_users(pg_temp.i(101)) where id = pg_temp.uid(5)), 'g2 · room_present_users (app antigua): apodo');
select pg_temp.as_service();
select pg_temp.t_ok(public.venue_push_name(pg_temp.biz(), pg_temp.uid(5)) = 'El Zorro Gris' and public.venue_push_name(pg_temp.biz(), pg_temp.uid(7)) = 'Real 7', 'g3 · nombre para push');
select pg_temp.t_ok(not has_function_privilege('authenticated', 'public.venue_push_name(uuid,uuid)', 'execute') and has_function_privilege('service_role', 'public.venue_push_name(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.venue_shown(uuid,uuid,uuid)', 'execute') and not has_function_privilege('anon', 'public.set_venue_identity(uuid,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.venue_names(uuid,uuid[])', 'execute') and not has_function_privilege('anon', 'public.my_venue_identity(uuid)', 'execute')
  and not has_table_privilege('authenticated', 'public.venue_identities', 'select') and not has_table_privilege('anon', 'public.venue_identities', 'select')
  and not has_table_privilege('authenticated', 'public.venue_identities', 'insert') and (select relrowsecurity from pg_class where oid = 'public.venue_identities'::regclass), 'g4 · permisos y RLS');

-- (h) borrar la cuenta borra los apodos
delete from public.messages where user_id = pg_temp.uid(5);
delete from public.gift_offers where from_user_id = pg_temp.uid(5);
delete from public.dm_conversations where id = pg_temp.i(601);
delete from auth.users where id = pg_temp.uid(5);
select pg_temp.t_ok(not exists (select 1 from public.venue_identities where user_id = pg_temp.uid(5)), 'h1 · borrado de cuenta');
SQL
echo "-- idempotencia y rollback"
cat "$M" "$M" "$R"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.list(4, 6) = 'Real 6|handle6', 'r1 · rollback: vuelve el nombre real', pg_temp.list(4, 6));
select pg_temp.t_ok(to_regprocedure('public.set_venue_identity(uuid,text,text)') is null and to_regclass('public.venue_identities') is not null, 'r2 · rollback: sin funciones nuevas; la tabla y sus datos se conservan');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.list(4, 6) = '@handle6|handle6', 'r3 · 301 otra vez, con la elección conservada', pg_temp.list(4, 6));
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
