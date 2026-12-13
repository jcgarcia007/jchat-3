#!/usr/bin/env bash
# Prueba LOCAL de la migración 299 (subchat de mesa: «En esta mesa» y «De paso»). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) anclados visibles / ocultos · (b) de paso con vista fresca, caducada, borrada; cambio de sala y de mesa
#   (c) dueño y personal de paso · (d) bloqueos, nombre oculto, incógnito, vetos, modo revisión · (e) sala principal y sala sin mesa
#   (f) sin acceso, otro local, anónimo, tabla sin permisos · 299 dos veces, rollback y 299 otra vez
# Necesita la 298 aplicada o la aplica ella misma dentro de la transacción. Solo contra el contenedor local.
#   bash supabase/scripts/test_299_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M298="$ROOT/supabase/migrations/298_table_visibility.sql"
M="$ROOT/supabase/migrations/299_table_room_people.sql"
R="$ROOT/supabase/rollbacks/299_table_room_people_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat "$M298"
cat <<'SQL'
-- 1 dueño (sin presencia) · 2 empleado · 5 A anclado y visible · 6 B anclado y oculto · 7 C mirando · 8 D sin mirar
-- 9 E con vista caducada · 10 anclado y bloqueado por C · 11 anclado con nombre oculto · 12 vetado · 13 otro local
-- 14 sin presencia · 15 incógnito · 16 miembro del grupo de revisión
select pg_temp.seed_user(n) from generate_series(1, 16) n;
create function pg_temp.biz() returns uuid language sql as $$ select 'e2990000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.other() returns uuid language sql as $$ select 'e2990000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e2990000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'T299', 't299', 40.0, -74.0, 100, true),
 (pg_temp.other(), pg_temp.uid(13), 'T299 B', 't299-b', 40.0, -74.0, 100, true);
insert into public.employees (business_id, user_id, role, status) values (pg_temp.biz(), pg_temp.uid(2), 'waiter', 'active');
set local session_replication_role = origin;
-- 101 principal · 102 subchat mesa 1 · 103 subchat mesa 2 · 104 sala sin mesa · 201 principal del otro local
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.biz(), 'Main', true), (pg_temp.i(201), pg_temp.other(), 'Main', true);
insert into public.rooms (id, business_id, name, parent_room_id) values (pg_temp.i(102), pg_temp.biz(), 'Table 1', pg_temp.i(101)), (pg_temp.i(103), pg_temp.biz(), 'Table 2', pg_temp.i(101));
insert into public.rooms (id, business_id, name) values (pg_temp.i(104), pg_temp.biz(), 'Terrace');
insert into public.tables (id, business_id, label, qr_token, short_code, room_id) values
 (pg_temp.i(301), pg_temp.biz(), 'Table 1', 't299-qr-1', 't9a2', pg_temp.i(102)),
 (pg_temp.i(302), pg_temp.biz(), 'Table 2', 't299-qr-2', 't9b3', pg_temp.i(103));
insert into public.room_geo_presence (room_id, user_id, expires_at)
select pg_temp.i(101), pg_temp.uid(n), now() + interval '10 minutes' from unnest(array[2,5,6,7,8,9,10,11,12,15,16]) n;
insert into public.room_geo_presence (room_id, user_id, expires_at) values (pg_temp.i(201), pg_temp.uid(13), now() + interval '10 minutes');
set local session_replication_role = replica;
update public.users set settings = jsonb_build_object('tableDisclosureSeenAt', now()) where id in (select pg_temp.uid(n) from generate_series(1, 16) n);
update public.users set settings = settings || '{"tableVisibility":"off"}' where id = pg_temp.uid(6);
update public.users set privacy_settings = '{"showNameInVenueGallery":false}' where id = pg_temp.uid(11);
update public.users set is_incognito = true where id = pg_temp.uid(15);
set local session_replication_role = origin;
insert into public.venue_table_seats (user_id, business_id, table_id, expires_at)
select pg_temp.uid(n), pg_temp.biz(), pg_temp.i(301), now() + interval '2 hours' from unnest(array[1,2,5,6,10,11,12,15]) n;
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.uid(7), pg_temp.uid(10));
insert into public.bans (business_id, room_id, user_id, banned_by) values (pg_temp.biz(), null, pg_temp.uid(12), pg_temp.uid(1));
insert into public.review_group_members (user_id, kind, status) values (pg_temp.uid(16), 'reviewer', 'active');
create temp table t_before on commit drop as select pg_get_functiondef('public.room_present_people(uuid)'::regprocedure) as def;
SQL
cat "$M"
cat <<'SQL'
create function pg_temp.n(p uuid) returns text language sql as $$ select ltrim(right(p::text, 12), '0') $$;
create function pg_temp.list(p_viewer int, p_room int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce(string_agg(pg_temp.n(p.id) || substr(p.relation, 1, 1), ',' order by pg_temp.n(p.id)::int), '') into v from public.room_people_tables(pg_temp.i(p_room)) p;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.cell(p_viewer int, p_room int, p_user int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce(p.display_name, p.username, '-') || '|' || coalesce(p.table_label, '-') into v from public.room_people_tables(pg_temp.i(p_room)) p where p.id = pg_temp.uid(p_user);
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.touch(p_user int, p_room int) returns text language plpgsql as $$
declare v text := 'ok';
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin perform public.touch_room_view(pg_temp.i(p_room)); exception when others then v := sqlerrm; end;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.clear(p_user int) returns void language plpgsql as $$
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  perform public.clear_room_view();
  perform pg_temp.as_service();
end $$;
create function pg_temp.views(p_user int) returns text language sql as $$ select coalesce(string_agg(right(room_id::text, 3), ','), '') from public.venue_room_views where user_id = pg_temp.uid(p_user) $$;
grant execute on function pg_temp.i(integer), pg_temp.biz(), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.n(uuid), pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text) to anon, authenticated;

-- (a) anclados. C (7) mira el subchat de la mesa 1: A (5) y 11 anclados; C de paso; B (oculto) no figura; 10 bloqueado; 12 vetado; 15 incógnito;
-- 2 (personal) y 1 (dueño) tienen un asiento viejo y no cuentan como anclados
select pg_temp.touch(7, 102);
select pg_temp.t_ok(pg_temp.list(7, 102) = '5a,7v,11a', 'a1 · C ve: A y 11 en la mesa, C de paso', pg_temp.list(7, 102));
select pg_temp.t_ok(pg_temp.cell(7, 102, 5) like '%|Table 1', 'a2 · el anclado lleva su mesa', pg_temp.cell(7, 102, 5));
select pg_temp.t_ok(pg_temp.cell(7, 102, 11) = '-|Table 1', 'a3 · nombre oculto: sin nombre ni usuario', pg_temp.cell(7, 102, 11));
select pg_temp.t_ok(pg_temp.list(5, 102) = '5a,7v,10a,11a', 'a4 · A sin mirar la sala se ve «en la mesa»; no está bloqueado con 10', pg_temp.list(5, 102));
select pg_temp.t_ok(pg_temp.list(10, 102) = '5a,10a,11a', 'a5 · bloqueo en los dos sentidos: 10 no ve a C', pg_temp.list(10, 102));
select pg_temp.t_ok(position('6' in pg_temp.list(5, 102)) = 0, 'a6 · B oculto y sin mirar no aparece');
select pg_temp.t_ok(pg_temp.list(6, 102) = '5a,6v,7v,10a,11a', 'a7 · B se ve a sí mismo «de paso»', pg_temp.list(6, 102));
select pg_temp.touch(6, 102);
select pg_temp.t_ok(pg_temp.list(7, 102) = '5a,6v,7v,11a', 'a8 · B mirando: de paso, no anclado', pg_temp.list(7, 102));
select pg_temp.t_ok(pg_temp.cell(7, 102, 6) like '%|-', 'a9 · y sin etiqueta de mesa', pg_temp.cell(7, 102, 6));
select pg_temp.clear(6);

-- (b) vistas
select pg_temp.touch(9, 102);
update public.venue_room_views set seen_at = now() - interval '2 minutes 50 seconds' where user_id = pg_temp.uid(9);
select pg_temp.t_ok(pg_temp.list(7, 102) = '5a,7v,9v,11a', 'b1 · vista de 2 min 50 s: sigue de paso', pg_temp.list(7, 102));
update public.venue_room_views set seen_at = now() - interval '3 minutes 1 second' where user_id = pg_temp.uid(9);
select pg_temp.t_ok(pg_temp.list(7, 102) = '5a,7v,11a', 'b2 · vista caducada (más de 3 min): desaparece', pg_temp.list(7, 102));
select pg_temp.touch(7, 102);
select pg_temp.t_ok(pg_temp.views(9) = '', 'b3 · el latido de otro limpia las vistas caducadas del local');
select pg_temp.touch(8, 102);
select pg_temp.t_ok(position('8v' in pg_temp.list(7, 102)) > 0, 'b4 · D abre el subchat: aparece');
select pg_temp.touch(8, 103);
select pg_temp.t_ok(pg_temp.views(8) = '103' and position('8v' in pg_temp.list(7, 102)) = 0 and position('8v' in pg_temp.list(7, 103)) > 0, 'b5 · cambia de sala: una sola fila, sale de una y entra en la otra', pg_temp.views(8));
select pg_temp.clear(8);
select pg_temp.t_ok(pg_temp.views(8) = '' and position('8v' in pg_temp.list(7, 103)) = 0, 'b6 · clear_room_view: desaparece');
-- cambio de mesa de A: escanea la mesa 2
select pg_temp.as_user(pg_temp.uid(5));
select public.set_my_table('t299-qr-2');
select pg_temp.as_service();
select pg_temp.t_ok(position('5a' in pg_temp.list(7, 102)) = 0 and position('5a' in pg_temp.list(7, 103)) > 0, 'b7 · cambio de mesa: deja la 1 y pasa a la 2', pg_temp.list(7, 102) || ' / ' || pg_temp.list(7, 103));
select pg_temp.touch(5, 102);
select pg_temp.t_ok(position('5v' in pg_temp.list(7, 102)) > 0 and pg_temp.cell(7, 102, 5) like '%|Table 2', 'b8 · anclado en la 2 y mirando la 1: de paso en la 1, con su mesa', pg_temp.cell(7, 102, 5));
select pg_temp.clear(5);
update public.venue_table_seats set table_id = pg_temp.i(301) where user_id = pg_temp.uid(5);
update public.venue_table_seats set expires_at = now() - interval '1 second' where user_id = pg_temp.uid(5);
select pg_temp.t_ok(position('5' in pg_temp.list(7, 102)) = 0, 'b9 · asiento caducado: ya no está en la mesa');
update public.venue_table_seats set expires_at = now() + interval '1 hour' where user_id = pg_temp.uid(5);

-- (c) dueño y personal
select pg_temp.t_ok(pg_temp.touch(1, 102) = 'ok' and pg_temp.touch(2, 102) = 'ok', 'c1 · dueño y personal pueden marcar la sala', pg_temp.views(1));
select pg_temp.t_ok(position(',1v,' in ',' || pg_temp.list(7, 102) || ',') > 0 and position(',2v,' in ',' || pg_temp.list(7, 102) || ',') > 0 and position(',1a,' in ',' || pg_temp.list(7, 102) || ',') = 0 and position(',2a,' in ',' || pg_temp.list(7, 102) || ',') = 0,
  'c2 · salen «de paso», nunca anclados, aunque tengan un asiento viejo', pg_temp.list(7, 102));
select pg_temp.t_ok(pg_temp.cell(7, 102, 1) like '%|-' and pg_temp.cell(7, 102, 2) like '%|-', 'c3 · sin etiqueta de mesa');
select pg_temp.clear(1);
select pg_temp.clear(2);
select pg_temp.t_ok(position(',1v,' in ',' || pg_temp.list(7, 102) || ',') = 0, 'c4 · el dueño sin mirar no figura');

-- (d) vetado e incógnito
select pg_temp.t_ok(pg_temp.touch(12, 102) <> 'ok' and position('12' in pg_temp.list(7, 102)) = 0, 'd1 · el vetado no marca ni figura');
select pg_temp.touch(15, 102);
select pg_temp.t_ok(position('15' in pg_temp.list(7, 102)) = 0 and position('15v' in pg_temp.list(15, 102)) + position('15a' in pg_temp.list(15, 102)) > 0, 'd2 · incógnito: solo se ve él', pg_temp.list(15, 102));
select pg_temp.t_ok(position('16' in pg_temp.list(7, 102) || pg_temp.list(7, 101)) = 0, 'd3 · modo revisión: el miembro del grupo no aparece en un local que no es del grupo');

-- (e) principal y sala sin mesa: todo el local, como room_present_people
create function pg_temp.same(p_viewer int, p_room int) returns boolean language plpgsql as $$
declare v boolean;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce((select array_agg(row(id, username, display_name, avatar_url, table_label)::text order by id) from public.room_people_tables(pg_temp.i(p_room)))
                  = (select array_agg(row(id, username, display_name, avatar_url, table_label)::text order by id) from public.room_present_people(pg_temp.i(p_room))), false)
         and not exists (select 1 from public.room_people_tables(pg_temp.i(p_room)) where relation <> 'present') into v;
  perform pg_temp.as_service();
  return v;
end $$;
select pg_temp.t_ok(pg_temp.same(7, 101), 'e1 · principal: las mismas personas y columnas que hoy, todas «present»', pg_temp.list(7, 101));
select pg_temp.t_ok(pg_temp.same(7, 104), 'e2 · sala sin mesa: igual', pg_temp.list(7, 104));
select pg_temp.t_ok((select def from t_before) = pg_get_functiondef('public.room_present_people(uuid)'::regprocedure), 'e3 · la 299 no toca room_present_people');

-- (f) sin acceso
select pg_temp.t_ok(pg_temp.list(14, 102) = '' and pg_temp.touch(14, 102) = 'no_access' and pg_temp.views(14) = '', 'f1 · sin presencia: nada', pg_temp.touch(14, 102));
select pg_temp.t_ok(pg_temp.list(13, 102) = '' and pg_temp.touch(13, 102) = 'no_access', 'f2 · persona de otro local: nada');
select pg_temp.as_user(pg_temp.uid(7));
select pg_temp.t_raises($q$select * from public.venue_room_views$q$, 'permission denied', 'f3 · la tabla no se lee directamente');
select pg_temp.t_raises($q$insert into public.venue_room_views (user_id, room_id, business_id) values (auth.uid(), pg_temp.i(102), pg_temp.biz())$q$, 'permission denied', 'f4 · ni se escribe directamente');
select pg_temp.as_service();
set local role anon;
select pg_temp.t_raises($q$select * from public.room_people_tables(pg_temp.i(102))$q$, 'permission denied', 'f5 · anónimo no lista');
select pg_temp.t_raises($q$select public.touch_room_view(pg_temp.i(102))$q$, 'permission denied', 'f6 · anónimo no marca');
select pg_temp.as_service();
select pg_temp.t_ok((select relrowsecurity from pg_class where oid = 'public.venue_room_views'::regclass), 'f7 · RLS activa');
SQL
echo "-- idempotencia y rollback"
cat "$M"
cat "$M"
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.room_people_tables(uuid)') is null and to_regprocedure('public.touch_room_view(uuid)') is null and to_regclass('public.venue_room_views') is null, 'g1 · rollback quita todo lo de la 299');
select pg_temp.t_ok((select def from t_before) = pg_get_functiondef('public.room_present_people(uuid)'::regprocedure), 'g2 · y no toca lo anterior');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.touch(7, 102);
select pg_temp.t_ok(pg_temp.list(7, 102) = '5a,7v,11a', 'g3 · 299 otra vez', pg_temp.list(7, 102));
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
