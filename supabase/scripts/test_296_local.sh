#!/usr/bin/env bash
# Prueba LOCAL de la migración 296 (acceso a las salas del local). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) con presencia en cualquier sala activa del local se entra a las salas sin contraseña; con contraseña hace falta además room_members
#   (b) sin presencia / caducada / otro local / anónimo: nada · veto de sala, de la sala principal y de local · silenciado · sala inactiva · dueño
#   (c) foto, nota de voz, mensaje fijado, reporte y lista de presentes en un subchat, como cliente
#   (d) modo revisión (262) · 296 dos veces, rollback y 296 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_296_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/296_venue_room_access.sql"
R="$ROOT/supabase/rollbacks/296_venue_room_access_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
-- 1 dueño A · 2 dueño B · 3 dueño C (grupo de revisión) · 5 entra por la principal · 6 entra por el /c/ del subchat · 7 sin presencia
-- 8 presencia caducada · 9 presencia solo en B · 10 vetado del subchat · 11 vetado de la principal · 12 vetado del local · 13 silenciado en el subchat
-- 14 con room_members y presencia en la principal · 15 con room_members sin presencia · 16 presencia solo en la sala inactiva
-- 17 revisor del grupo · 18 no miembro
select pg_temp.seed_user(n) from generate_series(1, 18) n;
create function pg_temp.a() returns uuid language sql as $$ select 'e2960000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.b() returns uuid language sql as $$ select 'e2960000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.c() returns uuid language sql as $$ select 'e2960000-0000-4000-8000-0000000000c0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e2960000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.a(), pg_temp.uid(1), 'T296 A', 't296-a', 40.0, -74.0, 100, true),
 (pg_temp.b(), pg_temp.uid(2), 'T296 B', 't296-b', 40.0, -74.0, 100, true),
 (pg_temp.c(), pg_temp.uid(3), 'T296 C', 't296-c', 40.0, -74.0, 100, true);
set local session_replication_role = origin;
-- A: 101 principal · 102 subchat de mesa · 103 sala libre · 104 con contraseña · 105 inactiva · B: 201 · C: 301 principal, 302 subchat
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.a(), 'Main', true), (pg_temp.i(201), pg_temp.b(), 'Main', true), (pg_temp.i(301), pg_temp.c(), 'Main', true);
insert into public.rooms (id, business_id, name, parent_room_id) values (pg_temp.i(102), pg_temp.a(), 'Table 1', pg_temp.i(101)), (pg_temp.i(302), pg_temp.c(), 'Table 1', pg_temp.i(301));
insert into public.rooms (id, business_id, name) values (pg_temp.i(103), pg_temp.a(), 'Terrace');
insert into public.rooms (id, business_id, name, parent_room_id, is_password_protected, password_hash) values (pg_temp.i(104), pg_temp.a(), 'VIP', pg_temp.i(101), true, extensions.crypt('x', extensions.gen_salt('bf')));
insert into public.rooms (id, business_id, name, parent_room_id, is_active) values (pg_temp.i(105), pg_temp.a(), 'Old', pg_temp.i(101), false);
insert into public.room_geo_presence (room_id, user_id, expires_at)
select pg_temp.i(r), pg_temp.uid(u), now() + interval '10 minutes'
  from (values (101,5),(102,6),(201,9),(101,10),(101,11),(102,11),(101,12),(101,13),(101,14),(105,16)) v(r,u);
insert into public.room_geo_presence (room_id, user_id, expires_at) values (pg_temp.i(101), pg_temp.uid(8), now() - interval '1 minute');
insert into public.bans (business_id, room_id, user_id, banned_by) values
 (null, pg_temp.i(102), pg_temp.uid(10), pg_temp.uid(1)),
 (null, pg_temp.i(101), pg_temp.uid(11), pg_temp.uid(1)),
 (pg_temp.a(), null, pg_temp.uid(12), pg_temp.uid(1));
insert into public.room_mutes (room_id, user_id, muted_by) values (pg_temp.i(102), pg_temp.uid(13), pg_temp.uid(1));
insert into public.room_members (room_id, user_id, expires_at) values (pg_temp.i(104), pg_temp.uid(14), now() + interval '1 hour'), (pg_temp.i(104), pg_temp.uid(15), now() + interval '1 hour');
insert into public.messages (id, room_id, user_id, body)
select pg_temp.i(1000 + r), pg_temp.i(r), pg_temp.uid(1), 'seed' from unnest(array[101,102,103,104,105]) r;
insert into public.messages (id, room_id, user_id, body) values (pg_temp.i(1302), pg_temp.i(302), pg_temp.uid(3), 'seed');
insert into public.pinned_messages (room_id, message_id, pinned_by) values (pg_temp.i(102), pg_temp.i(1102), pg_temp.uid(1));

-- qué salas de A ve y en cuáles escribe quien está conectado (con las políticas reales de messages)
create function pg_temp.reads() returns text language sql as $$
  select coalesce(string_agg(distinct right(room_id::text, 3), ',' order by right(room_id::text, 3)), '') from public.messages where body = 'seed' and room_id::text like 'e2960000-0000-4000-8000-000000000%' and room_id <> pg_temp.i(302) $$;
create function pg_temp.w(p_room int) returns boolean language plpgsql as $$
begin
  insert into public.messages (room_id, user_id, body) values (pg_temp.i(p_room), auth.uid(), 'hola');
  return true;
exception when insufficient_privilege then return false;
end $$;
create function pg_temp.writes() returns text language sql volatile as $$
  select coalesce(string_agg(r::text, ',' order by r), '') from (select r, pg_temp.w(r) ok from unnest(array[101,102,103,104,105]) r) x where ok $$;
create function pg_temp.check_access(p_user int, p_reads text, p_writes text, p_name text) returns void language plpgsql as $$
declare v_r text; v_w text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  v_r := pg_temp.reads();
  v_w := pg_temp.writes();
  perform pg_temp.as_service();
  delete from public.messages where body = 'hola';
  perform pg_temp.t_ok(v_r = p_reads and v_w = p_writes, p_name, 'lee [' || v_r || '] escribe [' || v_w || ']');
end $$;
create function pg_temp.anon_sees() returns boolean language plpgsql as $$
begin return exists (select 1 from public.messages); exception when insufficient_privilege then return false; end $$;
create function pg_temp.try(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return true; exception when others then return false; end $$;
grant execute on function pg_temp.try(text), pg_temp.anon_sees(), pg_temp.a(), pg_temp.b(), pg_temp.c(), pg_temp.i(integer), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid),
  pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text), pg_temp.reads(), pg_temp.w(integer), pg_temp.writes() to anon, authenticated;
SQL
cat "$M"
cat <<'SQL'
-- (a) (b) matriz de acceso · 101 principal, 102 subchat, 103 sala libre, 104 contraseña, 105 inactiva
select pg_temp.check_access(5,  '101,102,103', '101,102,103', 'a1 · entra por la principal: lee y escribe en el subchat y en la sala libre; no en la de contraseña');
select pg_temp.check_access(6,  '101,102,103', '101,102,103', 'a2 · entra por el /c/ de un subchat: lee y escribe en la principal');
select pg_temp.check_access(14, '101,102,103,104', '101,102,103,104', 'a3 · con room_members entra además en la de contraseña');
select pg_temp.check_access(15, '', '', 'a4 · room_members sin presencia en el local: nada');
select pg_temp.check_access(7,  '', '', 'b1 · sin presencia: nada');
select pg_temp.check_access(8,  '', '', 'b2 · presencia caducada: nada');
select pg_temp.check_access(9,  '', '', 'b3 · presencia en otro local: nada');
select pg_temp.check_access(10, '101,103', '101,103', 'b4 · vetado del subchat: el resto sí');
select pg_temp.check_access(11, '', '', 'b5 · vetado de la sala principal: fuera del local, aunque tenga presencia en el subchat');
select pg_temp.check_access(12, '', '', 'b6 · vetado del local: nada');
select pg_temp.check_access(13, '101,102,103', '101,103', 'b7 · silenciado en el subchat: lee, no escribe ahí');
select pg_temp.check_access(16, '105', '105', 'b8 · presencia solo en una sala inactiva: lo de hoy (esa sala) y no abre las demás');
select pg_temp.check_access(1,  '101,102,103,104,105', '101,102,103,104,105', 'b9 · el dueño, como hoy: todo');
select pg_temp.check_access(2,  '', '', 'b10 · el dueño de otro local: nada');
set local role anon;
select pg_temp.t_raises($q$select public.can_access_room(pg_temp.i(101))$q$, 'permission denied', 'b11 · anónimo no puede ejecutar can_access_room');
select pg_temp.t_ok(not pg_temp.anon_sees(), 'b12 · anónimo no ve mensajes');
select pg_temp.as_service();

-- (c) lo que cuelga de la sala, como cliente que entró por la principal
select pg_temp.as_user(pg_temp.uid(5));
select pg_temp.t_ok((select count(*) = 1 from public.pinned_messages p join public.messages m on m.id = p.message_id where p.room_id = pg_temp.i(102)), 'c1 · ve el mensaje fijado del subchat');
select pg_temp.t_ok((select public.can_access_room(pg_temp.i(102))), 'c2 · can_access_room del subchat');
select pg_temp.try(format($q$insert into public.messages (room_id, user_id, body, type, media_url) values (%L, %L, 'foto', 'photo', %L)$q$,
  pg_temp.i(102), pg_temp.uid(5), 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/post-media/' || pg_temp.uid(5) || '/a.jpg'));
select pg_temp.t_ok((select count(*) = 1 from public.messages where room_id = pg_temp.i(102) and type = 'photo'), 'c3 · foto en el subchat: se envía y se lee');
select pg_temp.try(format($q$insert into storage.objects (bucket_id, name, owner) values ('voice-notes', %L, %L)$q$, 'room/' || pg_temp.i(102) || '/' || pg_temp.uid(5) || '/v.m4a', pg_temp.uid(5)));
select pg_temp.try(format($q$insert into public.messages (room_id, user_id, body, type, media_url) values (%L, %L, '', 'voice', %L)$q$, pg_temp.i(102), pg_temp.uid(5), 'room/' || pg_temp.i(102) || '/' || pg_temp.uid(5) || '/v.m4a'));
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(6));
select pg_temp.t_ok((select count(*) = 1 from storage.objects where bucket_id = 'voice-notes' and name like 'room/' || pg_temp.i(102) || '/%'), 'c4 · nota de voz del subchat: se sube y otra persona la lee');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(5));
select pg_temp.t_ok(pg_temp.try($q$select public.report_content('message', pg_temp.i(1102), 'spam')$q$), 'c5 · puede reportar un mensaje del subchat');
select pg_temp.t_ok((select count(*) > 1 from public.room_present_people(pg_temp.i(102))), 'c6 · la lista de presentes del subchat ya no sale vacía');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(7));
select pg_temp.t_raises($q$insert into storage.objects (bucket_id, name, owner) values ('voice-notes', 'room/' || pg_temp.i(102) || '/' || pg_temp.uid(7) || '/v.m4a', pg_temp.uid(7))$q$, 'row-level security', 'c7 · sin presencia no sube audio al subchat');
select pg_temp.t_ok((select count(*) = 0 from storage.objects where bucket_id = 'voice-notes' and name like 'room/' || pg_temp.i(102) || '/%'), 'c8 · ni lo lee');
select pg_temp.as_service();

-- (d) modo revisión: local C es del grupo de prueba
insert into public.review_group_businesses (business_id, status) values (pg_temp.c(), 'active');
insert into public.review_group_members (user_id, kind, status) values (pg_temp.uid(17), 'reviewer', 'active');
update public.review_mode set enabled_until = now() + interval '1 day' where id;
select pg_temp.as_user(pg_temp.uid(17));
select pg_temp.t_ok((select public.review_join_room(pg_temp.i(301))), 'd1 · el revisor entra a la principal sin coordenadas');
select pg_temp.t_ok((select public.can_access_room(pg_temp.i(302))), 'd2 · y puede usar el subchat');
select pg_temp.t_ok(pg_temp.w(302), 'd3 · y escribir en él');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(18));
select pg_temp.t_ok((select not public.review_join_room(pg_temp.i(301))), 'd4 · quien no es del grupo no entra');
select pg_temp.t_ok((select reason = 'not_available' from public.check_geofence_and_join_room(pg_temp.i(301), 40.0, -74.0)), 'd5 · ni estando físicamente dentro');
select pg_temp.t_ok((select not public.can_access_room(pg_temp.i(302))), 'd6 · ni al subchat');
select pg_temp.as_service();
select pg_temp.t_ok(exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'idx_room_geo_presence_user_expires'), 'd7 · índice por persona');
select pg_temp.t_ok(has_function_privilege('authenticated', 'public.can_access_room(uuid)', 'execute') and not has_function_privilege('anon', 'public.can_access_room(uuid)', 'execute')
  and (select prosecdef and provolatile = 's' and proconfig is not null from pg_proc where oid = 'public.can_access_room(uuid)'::regprocedure), 'd8 · mismos permisos, SECURITY DEFINER, STABLE, search_path fijo');
SQL
echo "-- (e) idempotencia y rollback"
cat "$M"
cat "$M"
cat "$R"
cat <<'SQL'
select pg_temp.check_access(5, '101', '101', 'e1 · rollback: vuelve a exigir presencia en la sala');
select pg_temp.t_ok(not exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'idx_room_geo_presence_user_expires'), 'e2 · rollback quita el índice');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.check_access(5, '101,102,103', '101,102,103', 'e3 · 296 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
