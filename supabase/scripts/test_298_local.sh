#!/usr/bin/env bash
# Prueba LOCAL de la migración 298 («Mostrar mi mesa» encendido por defecto, con aviso). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) las cinco ramas de la regla de visibilidad · (b) la app vieja (solo privacy_settings) se comporta como hoy
#   (c) update_my_settings: claves nuevas, valores inválidos, la fecha la pone el servidor y no se puede falsear escribiendo en users
#   (d) dueño y personal nunca quedan anclados · (e) permisos · (g) app vieja y nueva a la vez
#   · 298 dos veces, rollback y 298 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_298_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/298_table_visibility.sql"
R="$ROOT/supabase/rollbacks/298_table_visibility_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
-- 1 dueño · 2 empleado · 5 sin elección ni aviso · 6 vio el aviso · 7 apagado y con aviso · 8 encendido sin aviso
-- 9 app vieja: showTableInVenueGallery=true · 10 app vieja: false (sin aviso) · 11 false y con aviso · 12 true y apagado nuevo
-- 13 valor guardado inválido · 14 quien mira · 15 sin presencia · 16 cuenta nueva para update_my_settings
-- 17-20 mezcla de app vieja y nueva (el interruptor viejo y la elección nueva)
select pg_temp.seed_user(n) from generate_series(1, 20) n;
create function pg_temp.biz() returns uuid language sql as $$ select 'e2980000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e2980000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'T298', 't298', 40.0, -74.0, 100, true);
set local session_replication_role = origin;
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.biz(), 'Main', true);
insert into public.tables (id, business_id, label, qr_token, short_code) values (pg_temp.i(201), pg_temp.biz(), 'Table 1', 't298-qr-1', 't2p9');
set local session_replication_role = replica;
insert into public.employees (business_id, user_id, role, status) values (pg_temp.biz(), pg_temp.uid(2), 'waiter', 'active');
set local session_replication_role = origin;
insert into public.room_geo_presence (room_id, user_id, expires_at)
select pg_temp.i(101), pg_temp.uid(n), now() + interval '10 minutes' from generate_series(2, 14) n;
set local session_replication_role = replica;
update public.users set settings = jsonb_build_object('tableDisclosureSeenAt', now()) where id in (pg_temp.uid(6), pg_temp.uid(11));
update public.users set settings = jsonb_build_object('tableDisclosureSeenAt', now(), 'tableVisibility', 'off') where id = pg_temp.uid(7);
update public.users set settings = '{"tableVisibility":"on"}' where id = pg_temp.uid(8);
update public.users set privacy_settings = '{"showTableInVenueGallery":true}' where id = pg_temp.uid(9);
update public.users set privacy_settings = '{"showTableInVenueGallery":false}' where id in (pg_temp.uid(10), pg_temp.uid(11));
update public.users set privacy_settings = '{"showTableInVenueGallery":true}', settings = '{"tableVisibility":"off"}' where id = pg_temp.uid(12);
update public.users set settings = '{"tableVisibility":"maybe"}' where id = pg_temp.uid(13);
set local session_replication_role = origin;
insert into public.venue_table_seats (user_id, business_id, table_id, expires_at)
select pg_temp.uid(n), pg_temp.biz(), pg_temp.i(201), now() + interval '2 hours' from generate_series(2, 13) n;

-- quién enseña mesa a quien mira (lista de números de usuario)
create function pg_temp.shown(p_viewer int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_viewer));
  select coalesce(string_agg(n, ',' order by n::int), '') into v
    from (select ltrim(right(p.id::text, 12), '0') n from public.room_present_people(pg_temp.i(101)) p where p.table_label is not null) x;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.set_as(p_user int, p_patch text) returns boolean language plpgsql as $$
declare ok boolean := true;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin perform public.update_my_settings(p_patch::jsonb); exception when others then ok := false; end;
  perform pg_temp.as_service();
  return ok;
end $$;
create function pg_temp.st(p_user int) returns jsonb language sql as $$ select settings from public.users where id = pg_temp.uid(p_user) $$;
create function pg_temp.direct(p_user int, p_sql_settings text) returns boolean language plpgsql as $$
declare ok boolean := true;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin update public.users set settings = p_sql_settings::jsonb where id = auth.uid(); exception when others then ok := false; end;
  perform pg_temp.as_service();
  return ok;
end $$;
create function pg_temp.vis(p_user int) returns text language plpgsql as $$
declare v jsonb;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  select public.my_table_visibility() into v;
  perform pg_temp.as_service();
  return (v->>'visible') || '/' || coalesce(v->>'choice', '-') || '/' || (v->>'disclosed');
end $$;
create function pg_temp.claim(p_user int) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin v := public.set_my_table('t298-qr-1'); exception when others then v := 'ERR ' || sqlerrm; end;
  perform pg_temp.as_service();
  return v;
end $$;
create function pg_temp.seat(p_user int) returns int language sql as $$ select count(*)::int from public.venue_table_seats where user_id = pg_temp.uid(p_user) and business_id = pg_temp.biz() $$;
grant execute on function pg_temp.i(integer), pg_temp.biz(), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text) to anon, authenticated;
SQL
cat "$M"
cat <<'SQL'
-- (a) (b) la regla, vista por otra persona. Visibles: 6 (aviso), 8 (encendido), 9 (app vieja true), 11 (false viejo + aviso)
select pg_temp.t_ok(pg_temp.shown(14) = '6,8,9,11', 'a1 · se ven: vio el aviso, encendido, elegido en la app vieja, y aviso con un false viejo', 'ven [' || pg_temp.shown(14) || ']');
select pg_temp.t_ok(position('5,' in pg_temp.shown(14) || ',') = 0, 'a2 · sin elección ni aviso: no se ve');
select pg_temp.t_ok(position('7' in pg_temp.shown(14)) = 0, 'a3 · apagado: no se ve aunque haya visto el aviso');
select pg_temp.t_ok(position('12' in pg_temp.shown(14)) = 0, 'a4 · apagado nuevo gana a un true viejo');
select pg_temp.t_ok(position('10' in pg_temp.shown(14)) = 0, 'b1 · app vieja con false y sin aviso: como hoy, no se ve');
select pg_temp.t_ok(position('13' in pg_temp.shown(14)) = 0, 'a5 · un valor inválido guardado cuenta como sin elección');
select pg_temp.t_ok(position('2,' in pg_temp.shown(14) || ',') = 0, 'd1 · el empleado no enseña mesa ni con un asiento anterior', 'ven [' || pg_temp.shown(14) || ']');
select pg_temp.t_ok(pg_temp.shown(5) = '5,6,8,9,11', 'a6 · cada cual ve siempre su propia mesa', 'ven [' || pg_temp.shown(5) || ']');
select pg_temp.t_ok(pg_temp.vis(5) = 'false/-/false', 'a7 · my_table_visibility: nueva', pg_temp.vis(5));
select pg_temp.t_ok(pg_temp.vis(6) = 'true/-/true', 'a8 · my_table_visibility: con aviso', pg_temp.vis(6));
select pg_temp.t_ok(pg_temp.vis(7) = 'false/off/true', 'a9 · my_table_visibility: apagada', pg_temp.vis(7));
select pg_temp.t_ok(pg_temp.vis(9) = 'true/-/false', 'a10 · my_table_visibility: true de la app vieja', pg_temp.vis(9));

-- (c) update_my_settings
select pg_temp.t_ok(pg_temp.set_as(16, '{"tableVisibility":"off"}') and pg_temp.st(16)->>'tableVisibility' = 'off', 'c1 · acepta off');
select pg_temp.t_ok(pg_temp.set_as(16, '{"tableVisibility":"on"}') and pg_temp.st(16)->>'tableVisibility' = 'on', 'c2 · acepta on');
select pg_temp.t_ok(not pg_temp.set_as(16, '{"tableVisibility":"yes"}') and not pg_temp.set_as(16, '{"tableVisibility":true}') and not pg_temp.set_as(16, '{"tableVisibility":null}'), 'c3 · rechaza otros valores');
select pg_temp.t_ok(not pg_temp.set_as(16, '{"tableDisclosureSeenAt":"2000-01-01T00:00:00Z"}') and not pg_temp.set_as(16, '{"tableDisclosureSeenAt":false}') and not pg_temp.set_as(16, '{"tableDisclosureSeenAt":null}'), 'c4 · «visto» solo admite true: el cliente no manda fechas');
select pg_temp.t_ok(pg_temp.set_as(16, '{"tableDisclosureSeenAt":true}') and (pg_temp.st(16)->>'tableDisclosureSeenAt')::timestamptz = now(), 'c5 · la fecha la pone el servidor', pg_temp.st(16)::text);
set local session_replication_role = replica;
update public.users set settings = settings || '{"tableDisclosureSeenAt":"2020-05-05T00:00:00+00:00"}' where id = pg_temp.uid(16);
set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.set_as(16, '{"tableDisclosureSeenAt":true}') and pg_temp.st(16)->>'tableDisclosureSeenAt' = '2020-05-05T00:00:00+00:00', 'c6 · repetir no mueve la primera fecha');
select pg_temp.t_ok(pg_temp.set_as(16, '{"notifWork":false}') and pg_temp.st(16)->>'tableVisibility' = 'on' and pg_temp.st(16)->>'notifWork' = 'false', 'c7 · fusiona: otra clave no borra la mesa');
select pg_temp.direct(16, '{"tableDisclosureSeenAt":"1999-01-01T00:00:00Z"}');
select pg_temp.t_ok(pg_temp.st(16)->>'tableDisclosureSeenAt' = '2020-05-05T00:00:00+00:00', 'c8 · escribiendo en users no se cambia la fecha', pg_temp.st(16)::text);
select pg_temp.direct(16, '{}');
select pg_temp.t_ok(pg_temp.st(16)->>'tableDisclosureSeenAt' is not null and pg_temp.st(16)->>'tableVisibility' = 'on', 'c9 · reescribir settings entero no borra el aviso ni la elección', pg_temp.st(16)::text);
select pg_temp.direct(5, '{"tableDisclosureSeenAt":"2020-01-01T00:00:00Z"}');
select pg_temp.t_ok(pg_temp.st(5)->>'tableDisclosureSeenAt' is null, 'c10 · escribiendo en users no se inventa el aviso', pg_temp.st(5)::text);
select pg_temp.direct(16, '{"tableVisibility":"off"}');
select pg_temp.t_ok(pg_temp.st(16)->>'tableVisibility' = 'off', 'c11 · la elección propia sí se puede escribir directamente');

-- (d) dueño y personal
select pg_temp.t_ok(pg_temp.claim(1) = 'Table 1' and pg_temp.seat(1) = 0, 'd2 · el dueño (sin presencia): recibe la etiqueta, sin asiento y sin error', pg_temp.claim(1));
select pg_temp.t_ok(pg_temp.claim(2) = 'Table 1' and pg_temp.seat(2) = 0, 'd3 · el empleado: recibe la etiqueta y se quita su asiento');
select pg_temp.t_ok(pg_temp.claim(14) = 'Table 1' and pg_temp.seat(14) = 1, 'd4 · el cliente presente queda anclado, como hoy');
select pg_temp.t_ok(pg_temp.claim(15) like 'ERR not_present%' and pg_temp.seat(15) = 0, 'd5 · sin presencia: not_present, como hoy', pg_temp.claim(15));

-- (e) permisos
select pg_temp.t_ok(not has_function_privilege('authenticated', 'public.table_is_visible(uuid)', 'execute') and not has_function_privilege('anon', 'public.table_is_visible(uuid)', 'execute'), 'e1 · table_is_visible es interna');
select pg_temp.t_ok(has_function_privilege('authenticated', 'public.my_table_visibility()', 'execute') and not has_function_privilege('anon', 'public.my_table_visibility()', 'execute'), 'e2 · my_table_visibility solo con sesión');
set local role anon;
select pg_temp.t_raises($q$select public.set_my_table('t298-qr-1')$q$, 'permission denied', 'e3 · anónimo no ancla');
select pg_temp.as_service();

-- (g) app vieja y nueva a la vez: la clave vieja enseña lo que de verdad pasa y su interruptor cuenta como elección
create function pg_temp.old_switch(p_user int, p_privacy text) returns void language plpgsql as $$
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  update public.users set privacy_settings = p_privacy::jsonb where id = auth.uid();
  perform pg_temp.as_service();
end $$;
create function pg_temp.pv(p_user int) returns text language sql as $$ select coalesce(privacy_settings->>'showTableInVenueGallery', '-') from public.users where id = pg_temp.uid(p_user) $$;
grant execute on function pg_temp.old_switch(integer,text) to authenticated;
select pg_temp.set_as(17, '{"tableDisclosureSeenAt":true}');
select pg_temp.t_ok(pg_temp.pv(17) = 'true' and pg_temp.vis(17) = 'true/-/true', 'g1 · visto el aviso: la app vieja ve el interruptor encendido', pg_temp.pv(17));
select pg_temp.old_switch(17, '{"showTableInVenueGallery":false}');
select pg_temp.t_ok(pg_temp.vis(17) = 'false/off/true', 'g2 · apagarlo en la app vieja oculta la mesa', pg_temp.vis(17));
select pg_temp.old_switch(17, '{"showTableInVenueGallery":true}');
select pg_temp.t_ok(pg_temp.vis(17) = 'true/on/true', 'g3 · encenderlo en la app vieja la vuelve a enseñar', pg_temp.vis(17));
select pg_temp.set_as(18, '{"tableVisibility":"on"}');
select pg_temp.t_ok(pg_temp.pv(18) = 'true', 'g4 · elegir «on» en la app nueva enciende la clave vieja', pg_temp.pv(18));
select pg_temp.set_as(18, '{"tableVisibility":"off"}');
select pg_temp.t_ok(pg_temp.pv(18) = 'false' and pg_temp.vis(18) = 'false/off/false', 'g5 · elegir «off» la apaga', pg_temp.pv(18));
select pg_temp.old_switch(18, '{"showTableInVenueGallery":false,"showNameInVenueGallery":false}');
select pg_temp.t_ok(pg_temp.vis(18) = 'false/off/false', 'g6 · guardar otro ajuste con el objeto entero no cambia la mesa', pg_temp.vis(18));
select pg_temp.old_switch(19, '{"showTableInVenueGallery":false,"showNameInVenueGallery":false}');
select pg_temp.t_ok(pg_temp.st(19)->>'tableVisibility' is null, 'g7 · el false por defecto de la app vieja no cuenta como elección', pg_temp.st(19)::text);
select pg_temp.set_as(19, '{"tableDisclosureSeenAt":true}');
select pg_temp.t_ok(pg_temp.pv(19) = 'true' and pg_temp.st(19)->>'tableVisibility' is null, 'g8 · el aviso refleja el estado sin inventar una elección', pg_temp.pv(19));
select pg_temp.set_as(20, '{"notifWork":false}');
select pg_temp.t_ok(pg_temp.pv(20) = '-', 'g9 · otros ajustes no tocan la clave vieja', pg_temp.pv(20));
SQL
echo "-- idempotencia y rollback"
cat "$M"
cat "$M"
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.shown(14) = '9,12,14', 'f1 · rollback: vuelve la regla de la 291 (solo showTableInVenueGallery)', pg_temp.shown(14));
select pg_temp.t_ok(not pg_temp.set_as(16, '{"tableVisibility":"on"}'), 'f2 · rollback: update_my_settings vuelve a rechazar la clave');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(position('6,8,9,11' in pg_temp.shown(14)) = 1, 'f3 · 298 otra vez', pg_temp.shown(14));
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
