#!/usr/bin/env bash
# Prueba LOCAL de la migración 294 (notas internas del menú en tabla propia). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) sin 294 (estado de producción): anónimo LEE las notas de un producto publicado
#   (b) con 294: nadie ajeno al local las lee; dueño lee/escribe; personal solo lee; el disparador mueve lo que escriba un panel viejo; select * sigue vivo
#   (c) 294 dos veces, rollback (las notas vuelven a menu_items) y 294 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_294_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/294_menu_item_staff_notes.sql"
R="$ROOT/supabase/rollbacks/294_menu_item_staff_notes_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
select pg_temp.seed_user(n) from generate_series(1, 5) n;   -- 1 dueño A · 2 dueño B · 3 empleado A (aceptado) · 4 invitado A (pendiente) · 5 cliente
create function pg_temp.a() returns uuid language sql as $$ select 'e2940000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.b() returns uuid language sql as $$ select 'e2940000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e2940000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug) values (pg_temp.a(), pg_temp.uid(1), 'T294 A', 't294-a'), (pg_temp.b(), pg_temp.uid(2), 'T294 B', 't294-b');
insert into public.menu_categories (id, business_id, name) values (pg_temp.i(101), pg_temp.a(), 'A'), (pg_temp.i(102), pg_temp.b(), 'B');
insert into public.menu_items (id, category_id, business_id, name, price_cents, is_published, staff_details, staff_details_alt, stock_count, low_stock_threshold) values
 (pg_temp.i(1), pg_temp.i(101), pg_temp.a(), 'A1', 100, true, 'secreto A', 'secret A', 1, 5),
 (pg_temp.i(2), pg_temp.i(102), pg_temp.b(), 'B1', 100, true, 'secreto B', null, null, 0),
 (pg_temp.i(3), pg_temp.i(101), pg_temp.a(), 'A3 sin notas', 100, true, null, null, null, 0);
insert into public.employees (business_id, user_id, role, status) values (pg_temp.a(), pg_temp.uid(3), 'staff', 'accepted'), (pg_temp.a(), pg_temp.uid(4), 'staff', 'pending');
set local session_replication_role = origin;
create temp table t_n on commit drop as select count(*) as n from public.notifications;
grant select on t_n to public;
grant execute on function pg_temp.a(), pg_temp.b(), pg_temp.i(integer), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid),
  pg_temp.t_ok(boolean,text,text), pg_temp.t_raises(text,text,text) to anon, authenticated;
create function pg_temp.as_anon() returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('request.jwt.claim.sub', '', true); set local role anon; end $$;
grant execute on function pg_temp.as_anon() to anon, authenticated;

-- (a) estado anterior: fuga (si 294 ya está aplicada en local, se deshace dentro de esta transacción)
SQL
cat "$R"
cat <<'SQL'
select pg_temp.as_anon();
select pg_temp.t_ok((select staff_details = 'secreto A' from public.menu_items where id = pg_temp.i(1)), 'a · sin 294 el anónimo LEE las notas internas');
select pg_temp.as_service();
SQL
cat "$M"
cat <<'SQL'
-- (b) con 294
create function pg_temp.note(n int) returns text language sql security definer as $$ select coalesce(staff_details,'-') || '/' || coalesce(staff_details_alt,'-') from public.menu_item_staff_notes where menu_item_id = pg_temp.i(n) $$;
create function pg_temp.cols(n int) returns boolean language sql security definer as $$ select staff_details is null and staff_details_alt is null from public.menu_items where id = pg_temp.i(n) $$;
create function pg_temp.rows(p_sql text) returns bigint language plpgsql as $$ declare k bigint; begin execute p_sql; get diagnostics k = row_count; return k; end $$;
grant execute on function pg_temp.note(integer), pg_temp.cols(integer), pg_temp.rows(text) to anon, authenticated;
select pg_temp.t_ok(pg_temp.note(1) = 'secreto A/secret A' and pg_temp.note(2) = 'secreto B/-' and pg_temp.note(3) is null, 'b1 · las notas se copiaron (solo productos con notas)');
select pg_temp.t_ok(pg_temp.cols(1) and pg_temp.cols(2), 'b2 · las columnas viejas quedan vacías');
select pg_temp.t_ok((select count(*) from public.notifications) = (select n from t_n), 'b3 · el vaciado no genera avisos de stock bajo');
select pg_temp.as_anon();
select pg_temp.t_ok((select staff_details is null and staff_details_alt is null from public.menu_items where id = pg_temp.i(1)), 'b4 · anónimo: la columna es nula');
select pg_temp.t_ok((select count(*) = 3 from (select * from public.menu_items where business_id in (pg_temp.a(), pg_temp.b())) s), 'b5 · anónimo: select * sobre menu_items funciona');
select pg_temp.t_raises('select * from public.menu_item_staff_notes', '42501', 'b6 · anónimo: la tabla de notas está denegada');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(5));
select pg_temp.t_ok((select count(*) from public.menu_item_staff_notes) = 0, 'b7 · cliente: 0 filas');
select pg_temp.t_ok((select count(*) = 3 from (select * from public.menu_items where business_id in (pg_temp.a(), pg_temp.b())) s), 'b8 · cliente: select * sobre menu_items funciona');
select pg_temp.t_raises($q$insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details) values (pg_temp.i(3), pg_temp.a(), 'x')$q$, '42501', 'b9 · cliente no inserta');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok((select count(*) from public.menu_item_staff_notes) = 0, 'b10 · invitado sin aceptar: 0 filas');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(3));
select pg_temp.t_ok((select count(*) = 1 and bool_and(business_id = pg_temp.a()) from public.menu_item_staff_notes), 'b11 · empleado: lee solo las de su local');
select pg_temp.t_ok(pg_temp.rows($q$update public.menu_item_staff_notes set staff_details = 'h'$q$) = 0, 'b12 · empleado no escribe');
select pg_temp.t_ok(pg_temp.rows($q$delete from public.menu_item_staff_notes$q$) = 0, 'b13 · empleado no borra');
select pg_temp.t_raises($q$insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details) values (pg_temp.i(3), pg_temp.a(), 'x')$q$, '42501', 'b14 · empleado no inserta');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(1));
select pg_temp.t_ok((select count(*) = 1 and bool_and(staff_details = 'secreto A') from public.menu_item_staff_notes), 'b15 · dueño: lee solo las suyas');
select pg_temp.t_ok(pg_temp.rows($q$update public.menu_item_staff_notes set staff_details = 'h' where menu_item_id = pg_temp.i(2)$q$) = 0, 'b16 · dueño no escribe las de otro local');
select pg_temp.t_raises($q$insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details) values (pg_temp.i(2), pg_temp.a(), 'x')$q$, '42501', 'b17 · no puede meter fila de un producto ajeno con su business_id');
select pg_temp.t_raises($q$insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details) values (pg_temp.i(3), pg_temp.b(), 'x')$q$, '42501', 'b18 · no puede meter business_id ajeno');
select pg_temp.t_raises($q$update public.menu_item_staff_notes set business_id = pg_temp.b() where menu_item_id = pg_temp.i(1)$q$, '42501', 'b19 · no puede mover su nota a otro local');
select pg_temp.t_ok(pg_temp.rows($q$insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details) values (pg_temp.i(3), pg_temp.a(), 'nueva') on conflict (menu_item_id) do update set staff_details = excluded.staff_details, business_id = excluded.business_id$q$) = 1, 'b20 · dueño inserta (upsert) la suya');
select pg_temp.t_ok(pg_temp.rows($q$delete from public.menu_item_staff_notes where menu_item_id = pg_temp.i(3)$q$) = 1, 'b21 · dueño borra la suya');
-- disparador (panel viejo)
select pg_temp.t_ok(pg_temp.rows($q$update public.menu_items set name = 'A1b', staff_details = 'cambiada', staff_details_alt = null where id = pg_temp.i(1)$q$) = 1, 'b22 · el panel viejo guarda');
select pg_temp.t_ok(pg_temp.note(1) = 'cambiada/secret A' and pg_temp.cols(1), 'b23 · UPDATE con nota: va a la tabla, la columna queda nula; el otro idioma se conserva');
select pg_temp.rows($q$update public.menu_items set name = 'A1c', staff_details = null, staff_details_alt = '' where id = pg_temp.i(1)$q$);
select pg_temp.t_ok(pg_temp.note(1) = 'cambiada/secret A' and pg_temp.cols(1), 'b24 · UPDATE con notas vacías: la nota se conserva');
insert into public.menu_items (id, category_id, business_id, name, price_cents, staff_details_alt) values (pg_temp.i(4), pg_temp.i(101), pg_temp.a(), 'A4', 1, 'al insertar');
select pg_temp.t_ok(pg_temp.note(4) = '-/al insertar' and pg_temp.cols(4), 'b25 · INSERT con nota: va a la tabla, la columna queda nula');
insert into public.menu_items (id, category_id, business_id, name, price_cents, staff_details) values (pg_temp.i(4), pg_temp.i(101), pg_temp.a(), 'A4', 1, 'upsert')
  on conflict (id) do update set staff_details = excluded.staff_details;
select pg_temp.t_ok(pg_temp.note(4) = 'upsert/al insertar' and pg_temp.cols(4), 'b26 · upsert sobre un producto existente');
insert into public.menu_items (id, category_id, business_id, name, price_cents) values (pg_temp.i(5), pg_temp.i(101), pg_temp.a(), 'A5 sin nota', 1);
select pg_temp.t_ok(pg_temp.note(5) is null, 'b27 · INSERT sin nota no crea fila');
select pg_temp.rows($q$delete from public.menu_items where id = pg_temp.i(4)$q$);
select pg_temp.t_ok(pg_temp.note(4) is null, 'b28 · borrar el producto borra su nota');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(2));
insert into public.menu_items (id, category_id, business_id, name, price_cents, staff_details) values (pg_temp.i(1), pg_temp.i(102), pg_temp.b(), 'robo', 1, 'pwned') on conflict (id) do nothing;
select pg_temp.t_ok(pg_temp.note(1) = 'cambiada/secret A', 'b29 · otro dueño NO pisa la nota con un INSERT que choca con el id ajeno');
select pg_temp.t_ok(pg_temp.rows($q$update public.menu_items set staff_details = 'pwned' where id = pg_temp.i(1)$q$) = 0 and pg_temp.note(1) = 'cambiada/secret A', 'b30 · ni con un UPDATE');
select pg_temp.as_service();
select pg_temp.t_ok(not has_table_privilege('anon', 'public.menu_item_staff_notes', 'SELECT') and not has_table_privilege('authenticated', 'public.menu_item_staff_notes', 'TRUNCATE')
  and (select relrowsecurity from pg_class where oid = 'public.menu_item_staff_notes'::regclass), 'b31 · RLS activo, sin permisos de anon ni TRUNCATE');
SQL
echo "-- (c) idempotencia y rollback"
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.note(1) = 'cambiada/secret A', 'c1 · 294 dos veces no pisa nada');
SQL
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(to_regclass('public.menu_item_staff_notes') is null and not exists (select 1 from pg_trigger where tgname like 'trg_menu_items_staff_notes%'), 'c2 · rollback quita tabla y disparadores');
select pg_temp.t_ok((select staff_details = 'cambiada' and staff_details_alt = 'secret A' from public.menu_items where id = pg_temp.i(1))
  and (select staff_details = 'secreto B' from public.menu_items where id = pg_temp.i(2)), 'c3 · las notas vuelven a menu_items');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok((select staff_details = 'cambiada' from public.menu_item_staff_notes where menu_item_id = pg_temp.i(1)), 'c4 · 294 otra vez: copiadas de nuevo');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
