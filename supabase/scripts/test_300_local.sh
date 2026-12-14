#!/usr/bin/env bash
# Prueba LOCAL de la migración 300 (una app vieja no reenciende una mesa apagada; «De paso» caduca a los 2 minutos).
# TODO dentro de UNA transacción que termina en ROLLBACK. Aplica 298, 299 y 300 dentro de ella. Solo contra el contenedor local.
#   bash supabase/scripts/test_300_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M298="$ROOT/supabase/migrations/298_table_visibility.sql"
M299="$ROOT/supabase/migrations/299_table_room_people.sql"
M="$ROOT/supabase/migrations/300_table_off_sticks_and_views_2min.sql"
R="$ROOT/supabase/rollbacks/300_table_off_sticks_and_views_2min_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat "$M298" "$M299"
cat <<'SQL'
-- 1 dueño · 5 apagó en la app nueva · 6 apagó en la app vieja · 7 encendido · 8 de paso · 9 mira
select pg_temp.seed_user(n) from generate_series(1, 9) n;
create function pg_temp.biz() returns uuid language sql as $$ select 'e3000000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e3000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'T300', 't300', 40.0, -74.0, 100, true);
set local session_replication_role = origin;
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.biz(), 'Main', true);
insert into public.rooms (id, business_id, name, parent_room_id) values (pg_temp.i(102), pg_temp.biz(), 'Table 1', pg_temp.i(101));
insert into public.tables (id, business_id, label, qr_token, short_code, room_id) values (pg_temp.i(301), pg_temp.biz(), 'Table 1', 't300-qr-1', 't3a2', pg_temp.i(102));
insert into public.room_geo_presence (room_id, user_id, expires_at)
select pg_temp.i(101), pg_temp.uid(n), now() + interval '10 minutes' from generate_series(5, 9) n;

create function pg_temp.rpc(p_user int, p_patch text) returns void language plpgsql as $$
begin perform pg_temp.as_user(pg_temp.uid(p_user)); perform public.update_my_settings(p_patch::jsonb); perform pg_temp.as_service(); end $$;
create function pg_temp.old(p_user int, p_privacy text) returns void language plpgsql as $$
begin perform pg_temp.as_user(pg_temp.uid(p_user)); update public.users set privacy_settings = p_privacy::jsonb where id = auth.uid(); perform pg_temp.as_service(); end $$;
create function pg_temp.direct(p_user int, p_settings text) returns void language plpgsql as $$
begin perform pg_temp.as_user(pg_temp.uid(p_user)); update public.users set settings = p_settings::jsonb where id = auth.uid(); perform pg_temp.as_service(); end $$;
create function pg_temp.s(p_user int) returns text language sql as $$
  select coalesce(settings->>'tableVisibility', '-') || '/' || coalesce(privacy_settings->>'showTableInVenueGallery', '-') || '/' || public.table_is_visible(id)::text
    from public.users where id = pg_temp.uid(p_user) $$;
grant execute on function pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.i(integer), pg_temp.biz() to anon, authenticated;
SQL
cat "$M"
cat <<'SQL'
-- (a) apagada: la escritura directa no la enciende
select pg_temp.rpc(5, '{"tableVisibility":"off"}');
select pg_temp.old(5, '{"showTableInVenueGallery":true,"showNameInVenueGallery":false}');
select pg_temp.t_ok(pg_temp.s(5) = 'off/false/false', 'a1 · apagada en la app nueva: la vieja no la enciende y la clave queda en false', pg_temp.s(5));
select pg_temp.old(5, '{"showTableInVenueGallery":true}');
select pg_temp.t_ok(pg_temp.s(5) = 'off/false/false', 'a2 · tampoco al insistir', pg_temp.s(5));
select pg_temp.direct(5, '{"tableVisibility":"on"}');
select pg_temp.t_ok(pg_temp.s(5) = 'off/false/false', 'a3 · escribiendo settings directamente tampoco', pg_temp.s(5));
select pg_temp.t_ok((select privacy_settings->>'showNameInVenueGallery' from public.users where id = pg_temp.uid(5)) is null, 'a4 · el resto del objeto que se escribe se respeta (se reemplazó sin esa clave)');
select pg_temp.rpc(5, '{"tableVisibility":"on"}');
select pg_temp.t_ok(pg_temp.s(5) = 'on/true/true', 'a5 · solo update_my_settings pasa de off a on', pg_temp.s(5));
-- (b) el apagado desde la app vieja sigue valiendo
select pg_temp.rpc(6, '{"tableDisclosureSeenAt":true}');
select pg_temp.old(6, '{"showTableInVenueGallery":false}');
select pg_temp.t_ok(pg_temp.s(6) = 'off/false/false', 'b1 · apagar en la app vieja oculta', pg_temp.s(6));
select pg_temp.old(6, '{"showTableInVenueGallery":true}');
select pg_temp.t_ok(pg_temp.s(6) = 'off/false/false', 'b2 · y ya no la reenciende sola', pg_temp.s(6));
-- (c) sin «off», la app vieja sigue como en la 298
select pg_temp.old(7, '{"showTableInVenueGallery":false}');
select pg_temp.old(7, '{"showTableInVenueGallery":true}');
select pg_temp.t_ok(pg_temp.s(7) = 'on/true/true', 'c1 · sin elección previa, encender en la app vieja funciona', pg_temp.s(7));

-- (d) «De paso» caduca a los 2 minutos
create function pg_temp.view(p_user int, p_age interval) returns void language sql as $$
  insert into public.venue_room_views (user_id, room_id, business_id, seen_at) values (pg_temp.uid(p_user), pg_temp.i(102), pg_temp.biz(), now() - p_age)
  on conflict on constraint venue_room_views_pkey do update set seen_at = excluded.seen_at $$;
create function pg_temp.sees(p_user int) returns boolean language plpgsql as $$
declare v boolean;
begin
  perform pg_temp.as_user(pg_temp.uid(9));
  select exists (select 1 from public.room_people_tables(pg_temp.i(102)) p where p.id = pg_temp.uid(p_user) and p.relation = 'visiting') into v;
  perform pg_temp.as_service();
  return v;
end $$;
select pg_temp.view(8, interval '110 seconds');
select pg_temp.t_ok(pg_temp.sees(8), 'd1 · vista de 110 s: de paso');
select pg_temp.view(8, interval '125 seconds');
select pg_temp.t_ok(not pg_temp.sees(8), 'd2 · vista de 125 s: ya no sale');
create function pg_temp.touch(p_user int) returns void language plpgsql as $$
begin perform pg_temp.as_user(pg_temp.uid(p_user)); perform public.touch_room_view(pg_temp.i(102)); perform pg_temp.as_service(); end $$;
select pg_temp.touch(7);
select pg_temp.t_ok(not exists (select 1 from public.venue_room_views where user_id = pg_temp.uid(8)), 'd3 · al tocar se limpian las de más de 2 minutos');
select pg_temp.t_ok(has_function_privilege('authenticated', 'public.touch_room_view(uuid)', 'execute') and not has_function_privilege('anon', 'public.touch_room_view(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.room_people_tables(uuid)', 'execute') and not has_function_privilege('anon', 'public.room_people_tables(uuid)', 'execute'), 'e1 · permisos sin cambios');
SQL
echo "-- idempotencia y rollback"
cat "$M" "$M" "$R"
cat <<'SQL'
select pg_temp.rpc(5, '{"tableVisibility":"off"}');
select pg_temp.old(5, '{"showTableInVenueGallery":true}');
select pg_temp.t_ok(pg_temp.s(5) = 'on/true/true', 'f1 · rollback: vuelve el guardián de la 298', pg_temp.s(5));
select pg_temp.view(8, interval '150 seconds');
select pg_temp.t_ok(pg_temp.sees(8), 'f2 · rollback: vuelven los 3 minutos');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.view(8, interval '150 seconds');
select pg_temp.t_ok(not pg_temp.sees(8), 'f3 · 300 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
