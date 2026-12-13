#!/usr/bin/env bash
# Prueba LOCAL de la migración 295 (cambiar el QR de una mesa: qr_token + short_code + QR de su subchat). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) solo el dueño o un admin de plataforma; anónimo, otro dueño, personal y clientes no
#   (b) cambian los tres valores; el /t/ viejo, la dirección legible vieja y el /c/ viejo de la sala dejan de resolver; asientos y registro
#   (c) mesa sin subchat, mesa inactiva o inexistente, admin; cambiar el QR de una sala queda registrado
#   (d) 295 dos veces, rollback y 295 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_295_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/295_regenerate_table_qr.sql"
R="$ROOT/supabase/rollbacks/295_regenerate_table_qr_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
select pg_temp.seed_user(n) from generate_series(1, 5) n;   -- 1 dueño A · 2 dueño B · 3 empleado A (aceptado) · 4 admin de plataforma · 5 cliente
create function pg_temp.a() returns uuid language sql as $$ select 'e2950000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.b() returns uuid language sql as $$ select 'e2950000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e2950000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug) values (pg_temp.a(), pg_temp.uid(1), 'T295 A', 't295-a'), (pg_temp.b(), pg_temp.uid(2), 'T295 B', 't295-b');
insert into public.employees (business_id, user_id, role, status) values (pg_temp.a(), pg_temp.uid(3), 'staff', 'accepted');
insert into public.admin_roles (user_id, role) values (pg_temp.uid(4), 'super_admin');
set local session_replication_role = origin;
-- 101 sala principal · 102 subchat de la mesa 1 · 1 mesa con subchat · 2 mesa sin subchat · 3 mesa inactiva · 4 mesa del local B
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.a(), 'Main', true);
insert into public.rooms (id, business_id, name, parent_room_id) values (pg_temp.i(102), pg_temp.a(), 'Mesa 1', pg_temp.i(101));
insert into public.tables (id, business_id, label, short_code, room_id, is_active) values
 (pg_temp.i(1), pg_temp.a(), 'Mesa 1', 'aaa2', pg_temp.i(102), true),
 (pg_temp.i(2), pg_temp.a(), 'Mesa 2', 'bbb2', null, true),
 (pg_temp.i(3), pg_temp.a(), 'Mesa 3', 'ccc2', null, false),
 (pg_temp.i(4), pg_temp.b(), 'Mesa 1', 'ddd2', null, true);
insert into public.venue_table_seats (user_id, business_id, table_id, expires_at) values
 (pg_temp.uid(5), pg_temp.a(), pg_temp.i(1), now() + interval '1 hour'),
 (pg_temp.uid(3), pg_temp.a(), pg_temp.i(2), now() + interval '1 hour');
create temp table t_old on commit drop as
  select (select qr_token from public.tables where id = pg_temp.i(1)) as ttok, (select qr_token from public.tables where id = pg_temp.i(2)) as ttok2,
         (select qr_token from public.rooms where id = pg_temp.i(102)) as stok, (select qr_token from public.rooms where id = pg_temp.i(101)) as mtok;
create temp table t_new (r jsonb) on commit drop;
grant select on t_old to public;
grant all on t_new to public;
create function pg_temp.as_anon() returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('request.jwt.claim.sub', '', true); set local role anon; end $$;
grant execute on function pg_temp.a(), pg_temp.b(), pg_temp.i(integer), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.as_anon(),
  pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text) to anon, authenticated;

SQL
cat "$M"
cat <<'SQL'
-- (a) quién puede
select pg_temp.as_anon();
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(1))$q$, 'permission denied', 'a1 · anónimo no puede ejecutar');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(2));
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(1))$q$, 'not_owner', 'a2 · el dueño de otro local no puede');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(3));
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(1))$q$, 'not_owner', 'a3 · el personal no puede');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(5));
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(1))$q$, 'not_owner', 'a4 · un cliente no puede');
select pg_temp.t_raises($q$select public.next_table_short_code(pg_temp.a())$q$, 'permission denied', 'a5 · el ayudante interno no se puede llamar');
select pg_temp.as_service();
select pg_temp.t_ok((select qr_token = (select ttok from t_old) and short_code = 'aaa2' from public.tables where id = pg_temp.i(1)), 'a6 · nada cambió con los intentos rechazados');

-- (b) el dueño cambia su mesa con subchat
select pg_temp.as_user(pg_temp.uid(1));
insert into t_new select public.regenerate_table_qr_token(pg_temp.i(1));
select pg_temp.as_service();
select pg_temp.t_ok((select array_agg(k order by k) = array['qr_token','short_code'] from t_new, jsonb_object_keys(r) k), 'b1 · devuelve solo qr_token y short_code (nunca el de la sala)');
select pg_temp.t_ok((select t.qr_token = n.r->>'qr_token' and t.qr_token <> o.ttok from public.tables t, t_new n, t_old o where t.id = pg_temp.i(1)), 'b2 · cambió el QR de la mesa');
select pg_temp.t_ok((select t.short_code = n.r->>'short_code' and t.short_code <> 'aaa2' and length(t.short_code) = 4 from public.tables t, t_new n where t.id = pg_temp.i(1)), 'b3 · cambió el código corto');
select pg_temp.t_ok((select qr_token <> (select stok from t_old) from public.rooms where id = pg_temp.i(102)), 'b4 · cambió el QR de la sala del subchat');
select pg_temp.t_ok((select qr_token = (select mtok from t_old) from public.rooms where id = pg_temp.i(101)), 'b5 · el QR de la sala principal no cambia');
select pg_temp.as_anon();
select pg_temp.t_ok(not exists (select 1 from public.resolve_table_qr((select ttok from t_old))), 'b6 · el /t/ viejo ya no resuelve');
select pg_temp.t_ok((select count(*) = 1 from public.resolve_table_qr((select r->>'qr_token' from t_new))), 'b7 · el /t/ nuevo resuelve');
select pg_temp.t_ok(not exists (select 1 from public.resolve_venue_entry('t295-a', '1', 'aaa2')), 'b8 · la dirección legible vieja ya no resuelve');
select pg_temp.t_ok((select table_qr_token = (select r->>'qr_token' from t_new) from public.resolve_venue_entry('t295-a', '1', (select r->>'short_code' from t_new))), 'b9 · la dirección legible nueva resuelve a la mesa');
select pg_temp.t_ok(not exists (select 1 from public.resolve_venue_entry(p_token => (select stok from t_old))), 'b10 · el /c/ viejo del subchat ya no entra');
select pg_temp.as_service();
select pg_temp.t_ok(not exists (select 1 from public.venue_table_seats where table_id = pg_temp.i(1)), 'b11 · se quitan los asientos puestos con el código viejo');
select pg_temp.t_ok(exists (select 1 from public.venue_table_seats where table_id = pg_temp.i(2)), 'b12 · los asientos de otras mesas quedan');
select pg_temp.t_ok((select count(*) = 1 from public.security_logs where action = 'table_qr_regenerated' and actor_id = pg_temp.uid(1) and target_type = 'table' and target_id = pg_temp.i(1)), 'b13 · queda en el registro');
select pg_temp.t_ok(not exists (select 1 from public.security_logs l, t_new n, t_old o where l.target_id = pg_temp.i(1)
  and (l.detail like '%' || (n.r->>'qr_token') || '%' or l.detail like '%' || o.ttok || '%' or l.detail like '%' || (n.r->>'short_code') || '%' or l.detail like '%' || o.stok || '%')), 'b14 · el registro no guarda códigos');

-- (c) sin subchat, inactiva, inexistente, admin, salas
select pg_temp.as_user(pg_temp.uid(1));
select pg_temp.t_ok((select public.regenerate_table_qr_token(pg_temp.i(2)) ? 'qr_token'), 'c1 · mesa sin subchat: funciona');
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(3))$q$, 'table_inactive', 'c2 · mesa inactiva');
select pg_temp.t_raises($q$select public.regenerate_table_qr_token(pg_temp.i(999))$q$, 'table_not_found', 'c3 · mesa inexistente');
select pg_temp.t_ok((select length(public.regenerate_table_code(pg_temp.i(2))) = 4), 'c4 · regenerate_table_code sigue funcionando');
select pg_temp.t_ok((select public.regenerate_room_qr_token(pg_temp.i(101)) <> (select mtok from t_old)), 'c5 · el QR de la sala principal se cambia como antes');
select pg_temp.as_service();
select pg_temp.t_ok((select qr_token <> (select ttok2 from t_old) from public.tables where id = pg_temp.i(2)), 'c6 · cambió la mesa sin subchat');
select pg_temp.t_ok((select count(*) = 1 from public.security_logs where action = 'room_qr_regenerated' and actor_id = pg_temp.uid(1) and target_id = pg_temp.i(101)), 'c7 · el cambio del QR de sala queda en el registro');
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok((select public.regenerate_table_qr_token(pg_temp.i(4)) ? 'qr_token'), 'c8 · un admin de plataforma puede');
select pg_temp.as_service();
select pg_temp.t_ok(not has_function_privilege('anon', 'public.regenerate_table_qr_token(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.regenerate_table_qr_token(uuid)', 'execute')
  and (select prosecdef and proconfig is not null from pg_proc where oid = 'public.regenerate_table_qr_token(uuid)'::regprocedure), 'c9 · SECURITY DEFINER, search_path fijo, solo authenticated');
SQL
echo "-- (d) idempotencia y rollback"
cat "$M"
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.regenerate_table_qr_token(uuid)') is not null, 'd1 · 295 varias veces');
SQL
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.regenerate_table_qr_token(uuid)') is null and to_regprocedure('public.next_table_short_code(uuid)') is null, 'd2 · rollback quita las funciones nuevas');
select pg_temp.as_user(pg_temp.uid(1));
select pg_temp.t_ok((select length(public.regenerate_table_code(pg_temp.i(2))) = 4) and (select public.regenerate_room_qr_token(pg_temp.i(101)) is not null), 'd3 · las funciones anteriores siguen funcionando');
select pg_temp.as_service();
select pg_temp.t_ok((select count(*) = 1 from public.security_logs where action = 'room_qr_regenerated' and target_id = pg_temp.i(101)), 'd4 · tras el rollback la sala ya no registra');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.regenerate_table_qr_token(uuid)') is not null, 'd5 · 295 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
