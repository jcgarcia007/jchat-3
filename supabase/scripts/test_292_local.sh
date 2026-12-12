#!/usr/bin/env bash
# Prueba LOCAL de la migración 292 (permisos de columna de menu_items). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) sin 292 (se aplica el rollback para partir del estado de producción): el dueño NO puede guardar name_alt/description_alt/staff_details/staff_details_alt
#   (b) con 292: el dueño guarda el formulario completo; cliente, empleado, dueño de otro local y anónimo NO cambian nada; image_url y sort siguen sin permiso
#   (c) 292 dos veces, rollback y 292 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_292_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/292_menu_items_owner_update_grants.sql"
R="$ROOT/supabase/rollbacks/292_menu_items_owner_update_grants_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\nset local session_replication_role = replica;\n'
cat <<'SQL'
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
select v.id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', v.email, now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()
from (values ('e3920000-0000-4000-8000-000000000001'::uuid,'t292-owner@t.invalid'),('e3920000-0000-4000-8000-000000000002','t292-other@t.invalid'),
             ('e3920000-0000-4000-8000-000000000003','t292-client@t.invalid'),('e3920000-0000-4000-8000-000000000004','t292-staff@t.invalid')) v(id,email);
insert into public.businesses (id, owner_id, name, slug) values
 ('e3920000-0000-4000-8000-0000000000b1','e3920000-0000-4000-8000-000000000001','T292 A','t292-a'),
 ('e3920000-0000-4000-8000-0000000000b2','e3920000-0000-4000-8000-000000000002','T292 B','t292-b');
insert into public.menu_categories (id, business_id, name) values
 ('e3920000-0000-4000-8000-0000000000c1','e3920000-0000-4000-8000-0000000000b1','A cat'),
 ('e3920000-0000-4000-8000-0000000000c2','e3920000-0000-4000-8000-0000000000b2','B cat');
insert into public.menu_items (id, category_id, business_id, name, price_cents) values
 ('e3920000-0000-4000-8000-0000000000a1','e3920000-0000-4000-8000-0000000000c1','e3920000-0000-4000-8000-0000000000b1','A item',100),
 ('e3920000-0000-4000-8000-0000000000a2','e3920000-0000-4000-8000-0000000000c2','e3920000-0000-4000-8000-0000000000b2','B item',100);
insert into public.employees (business_id, user_id, role, status) values ('e3920000-0000-4000-8000-0000000000b1','e3920000-0000-4000-8000-000000000004','staff','accepted');
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
-- upd(): ejecuta un UPDATE como un usuario (o anónimo) y apunta si dio error 42501 / cuántas filas cambió.
create function pg_temp.upd(uid text, sql text, expect text, n text) returns void language plpgsql as $$
declare k bigint;
begin
  if uid = 'anon' then perform set_config('request.jwt.claims', '{"role":"anon"}', true); execute 'set local role anon';
  else perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true); execute 'set local role authenticated'; end if;
  begin
    execute sql; get diagnostics k = row_count;
    reset role;
    insert into t_out values ((expect = 'rows:' || k), n || ' [filas=' || k || ']');
  exception when others then
    reset role;
    insert into t_out values ((expect = 'err:' || sqlstate), n || ' [' || sqlstate || ']');
  end;
end $$;
SQL
echo "-- (a) estado previo a 292"
cat "$R"
cat <<'SQL'
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name_alt='x' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'a1 sin 292: dueño name_alt falla');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name='n', staff_details='x' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'a2 sin 292: una columna sin permiso tumba toda la sentencia');
SQL
echo "-- (b) con 292"
cat "$M"
cat <<'SQL'
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name='n', name_alt='a', description_alt='b', staff_details='c', staff_details_alt='d', price_cents=5, station='bar' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'rows:1', 'b1 dueño guarda formulario completo');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set image_url='x' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'b2 image_url sigue sin permiso');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set sort=9 where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'b3 sort sigue sin permiso');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name_alt='x' where id='e3920000-0000-4000-8000-0000000000a2'$q$, 'rows:0', 'b4 dueño NO toca producto de otro local');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set category_id='e3920000-0000-4000-8000-0000000000c2' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'b5 dueño NO mueve su producto a categoría de otro local');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_categories set name='x' where id='e3920000-0000-4000-8000-0000000000c2'$q$, 'rows:0', 'b6 dueño NO toca categoría de otro local');
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_categories set name_alt='x' where id='e3920000-0000-4000-8000-0000000000c1'$q$, 'err:42501', 'b7 menu_categories.name_alt sigue sin permiso (el panel no la escribe)');
select pg_temp.upd('e3920000-0000-4000-8000-000000000002', $q$update public.menu_items set name_alt='h', staff_details='h', name='h' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'rows:0', 'b8 dueño de otro local NO toca columnas nuevas');
select pg_temp.upd('e3920000-0000-4000-8000-000000000003', $q$update public.menu_items set name_alt='h', staff_details='h', name='h' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'rows:0', 'b9 cliente NO cambia nada');
select pg_temp.upd('e3920000-0000-4000-8000-000000000004', $q$update public.menu_items set name_alt='h', staff_details='h', name='h' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'rows:0', 'b10 empleado NO cambia nada');
select pg_temp.upd('e3920000-0000-4000-8000-000000000004', $q$update public.menu_categories set name='h' where id='e3920000-0000-4000-8000-0000000000c1'$q$, 'rows:0', 'b11 empleado NO cambia categorías');
select pg_temp.upd('anon', $q$update public.menu_items set name_alt='h' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'b12 anónimo NO puede');
select 'b13 los datos del otro local y del cliente no cambiaron'::text as n, ((select name_alt is null and staff_details is null from public.menu_items where id='e3920000-0000-4000-8000-0000000000a2')
  and (select name = 'n' and name_alt = 'a' from public.menu_items where id='e3920000-0000-4000-8000-0000000000a1')) as ok \gset
insert into t_out values (:'ok', :'n');
SQL
echo "-- (c) idempotencia y rollback"
cat "$M" "$R"
cat <<'SQL'
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name_alt='x' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'err:42501', 'c1 tras rollback vuelve el 403 (estado de producción)');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.upd('e3920000-0000-4000-8000-000000000001', $q$update public.menu_items set name_alt='y' where id='e3920000-0000-4000-8000-0000000000a1'$q$, 'rows:1', 'c2 292 otra vez: vuelve a funcionar');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name from t_out;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where not ok) || ' FAIL' from t_out;
rollback;
SQL
} > "$TMP"
docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1 | grep -v '^SET$\|^GRANT$\|^REVOKE$'
rm -f "$TMP"
