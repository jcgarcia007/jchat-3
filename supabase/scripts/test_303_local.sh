#!/usr/bin/env bash
# Prueba LOCAL de la migración 303 (salir del local te quita al momento).
# TODO en UNA transacción que termina en ROLLBACK: aplica 298-303 dentro de ella. Solo contra el contenedor local.
#   bash supabase/scripts/test_303_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
S="$ROOT/supabase/migrations"
M="$S/303_leave_venue.sql"
R="$ROOT/supabase/rollbacks/303_leave_venue_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat "$S/298_table_visibility.sql" "$S/299_table_room_people.sql" "$S/300_table_off_sticks_and_views_2min.sql" "$S/301_venue_identities.sql" "$S/302_nickname_vs_shown_names.sql"
cat <<'SQL'
-- 1 dueño · 4 B (se queda) · 5 A (sale)
select pg_temp.seed_user(n) from generate_series(1, 5) n;
create function pg_temp.biz(n int default 0) returns uuid language sql as $$ select ('e3030000-0000-4000-8000-0000000000a' || n)::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e3030000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'Bar Prueba', 't303', 40.0, -74.0, 100, true),
 (pg_temp.biz(1), pg_temp.uid(1), 'Otro Bar', 't303b', 40.0, -74.0, 100, true);
insert into public.rooms (id, business_id, name, is_main) values
 (pg_temp.i(101), pg_temp.biz(), 'Main', true), (pg_temp.i(102), pg_temp.biz(), 'Mesa 1', false), (pg_temp.i(103), pg_temp.biz(1), 'Main', true);
insert into public.tables (id, business_id, label, room_id, qr_token) values (pg_temp.i(201), pg_temp.biz(), '1', pg_temp.i(102), 't303-mesa-1');
insert into public.room_geo_presence (room_id, user_id, expires_at)
  select pg_temp.i(r), pg_temp.uid(u), now() + interval '10 minutes' from (values (101), (102), (103)) rr(r), (values (4), (5)) uu(u);
insert into public.venue_room_views (user_id, room_id, business_id, seen_at)
  select pg_temp.uid(u), pg_temp.i(102), pg_temp.biz(), now() from (values (4), (5)) uu(u);
insert into public.venue_table_seats (user_id, business_id, table_id, set_at, expires_at)
  select pg_temp.uid(u), pg_temp.biz(), pg_temp.i(201), now(), now() + interval '1 hour' from (values (4), (5)) uu(u);
insert into public.match_presence (user_id, business_id, expires_at, method)
  select pg_temp.uid(u), pg_temp.biz(), now() + interval '1 hour', 'geo' from (values (4), (5)) uu(u);
insert into public.venue_identities (user_id, business_id, mode, nickname, nickname_active)
  values (pg_temp.uid(5), pg_temp.biz(), 'nickname', 'Gato', true);
set local session_replication_role = origin;
grant execute on function pg_temp.i(integer), pg_temp.biz(integer), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.t_ok(boolean,text,text) to anon, authenticated;
create function pg_temp.mine(p_user int, p_biz int default 0) returns text language sql as $$
  select concat_ws(' ',
    (select count(*) from public.room_geo_presence g join public.rooms r on r.id = g.room_id where g.user_id = pg_temp.uid(p_user) and r.business_id = pg_temp.biz(p_biz)),
    (select count(*) from public.venue_room_views where user_id = pg_temp.uid(p_user) and business_id = pg_temp.biz(p_biz)),
    (select count(*) from public.venue_table_seats where user_id = pg_temp.uid(p_user) and business_id = pg_temp.biz(p_biz)),
    (select count(*) from public.match_presence where user_id = pg_temp.uid(p_user) and business_id = pg_temp.biz(p_biz) and expires_at > now()),
    (select count(*) from public.venue_identities where user_id = pg_temp.uid(p_user) and business_id = pg_temp.biz(p_biz) and nickname_active)) $$;
create function pg_temp.seen_by_b() returns boolean language plpgsql as $$
declare v boolean;
begin
  perform pg_temp.as_user(pg_temp.uid(4));
  select exists (select 1 from public.room_present_people(pg_temp.i(101)) p where p.id = pg_temp.uid(5)) into v;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.call(p_user int) returns text language plpgsql as $$
declare v text := 'OK';
begin
  if p_user is null then perform set_config('request.jwt.claims', '', true); else perform pg_temp.as_user(pg_temp.uid(p_user)); end if;
  begin perform public.leave_venue(pg_temp.biz()); exception when others then v := sqlerrm; end;
  perform pg_temp.as_service();
  return v;
end $$;
SQL
cat "$M" "$M"
cat <<'SQL'
select pg_temp.t_ok(has_function_privilege('authenticated', 'public.leave_venue(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.leave_venue(uuid)', 'execute'), '1 · solo authenticated');
select pg_temp.t_ok(pg_temp.call(null) = 'auth_required', '2 · sin sesión: auth_required', pg_temp.call(null));
select pg_temp.t_ok(pg_temp.mine(5) = '2 1 1 1 1' and pg_temp.seen_by_b(), '3 · antes: A está y B lo ve', pg_temp.mine(5));
select pg_temp.t_ok(pg_temp.call(5) = 'OK', '4 · A sale');
select pg_temp.t_ok(pg_temp.mine(5) = '0 0 0 0 1', '5 · A sin presencia, vista, mesa ni Match; conserva su apodo', pg_temp.mine(5));
select pg_temp.t_ok(not pg_temp.seen_by_b(), '6 · B deja de verlo al momento');
select pg_temp.t_ok(pg_temp.mine(4) = '2 1 1 1 0', '7 · las filas de B siguen', pg_temp.mine(4));
select pg_temp.t_ok(pg_temp.mine(5, 1) like '1 %', '8 · en otro local A sigue presente', pg_temp.mine(5, 1));
select pg_temp.t_ok(pg_temp.call(5) = 'OK', '9 · salir dos veces no falla');
select 'MD5 ' || md5(prosrc) from pg_proc where oid = 'public.leave_venue(uuid)'::regprocedure;
SQL
echo "-- rollback"
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.leave_venue(uuid)') is null, '10a · el rollback quita la función');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.leave_venue(uuid)') is not null, '10b · 303 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT|MD5)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
