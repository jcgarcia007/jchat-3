#!/usr/bin/env bash
# Prueba LOCAL de la migración 280 (seguridad L1-1). TODO dentro de UNA transacción que termina en ROLLBACK
# (258…279 se aplican dentro; la 280 dos veces, después su rollback y otra vez la 280). Solo contra el contenedor local.
#   bash supabase/scripts/test_280_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/280_security_l1_cross_business_radius.sql"
R="$ROOT/supabase/rollbacks/280_security_l1_cross_business_radius_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-7][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=279'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
cat "$M" "$M" "$R"
cat <<'SQL'
create temp table t_rb on commit drop as select count(*) as n from pg_policies where policyname like 'l1 same business%';
SQL
cat "$M"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
create function pg_temp.err(q text, expected text, n text) returns void language plpgsql as $$
begin
  execute q;
  insert into t_out values (false, n || ' (no error)');
exception when others then
  insert into t_out values (sqlerrm like '%' || expected || '%' or sqlstate = expected, n || ' [' || sqlerrm || ']');
end $$;
-- ok only if the statement runs AND touches at least one row (an RLS-filtered update of 0 rows must not count as working)
create function pg_temp.noerr(q text, n text) returns void language plpgsql as $$
declare k bigint;
begin
  execute q;
  get diagnostics k = row_count;
  insert into t_out values (k > 0, n || case when k > 0 then '' else ' (0 rows)' end);
exception when others then
  insert into t_out values (false, n || ' [' || sqlerrm || ']');
end $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2800000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- fills {n} with the quoted uuid number n
create function pg_temp.q(s text) returns text language plpgsql as $$
declare m text;
begin
  for m in select (regexp_matches(s, '\{(\d+)\}', 'g'))[1] loop s := replace(s, '{' || m || '}', quote_literal(pg_temp.u(m::int))); end loop;
  return s;
end $$;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.svc() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('role', 'service_role', true);
end $$;
grant execute on all functions in schema pg_temp to public;

select pg_temp.chk((select n = 0 from t_rb), '0: the rollback removes every policy of 280');
select pg_temp.chk((select count(*) = 27 from pg_policies where policyname like 'l1 same business%' and permissive = 'RESTRICTIVE'), '0: 27 restrictive policies after rollback + reapply');
select pg_temp.chk(not has_function_privilege('anon', 'public.room_belongs_to_business(uuid,uuid)', 'execute'), '0: anon cannot call the helper');

-- 1 = owner A, 2 = owner B, 3 = platform admin (admin_roles), 4/5 = staff users
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u280' || n || '@example.com' from generate_series(1, 5) n;
insert into public.users (id, username) select pg_temp.u(n), 'u280_' || n from generate_series(1, 5) n on conflict (id) do nothing;
update public.users set plan = 'pro' where id in (pg_temp.u(1), pg_temp.u(2));
insert into public.admin_roles (user_id, role) values (pg_temp.u(3), 'super_admin');
update public.platform_config set business_radius_max_m = 50, business_radius_min_m = 10 where id;

-- A = 1xx, B = 2xx: business 100/200, category x10, item x20, second item x21, location x30/x31, supplier x40, modifier group x50,
-- table x60, custom role x70, room x80, second room x81, message x90, employee x95
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, status, is_active, plan, radius_m, geofence_radius_m)
  select pg_temp.u(b * 100), pg_temp.u(b), 'Bar 280 ' || b, 'bar-280-' || b, 'verified', true, 'pro', 50, 50 from generate_series(1, 2) b;
insert into public.menu_categories (id, business_id, name) select pg_temp.u(b * 100 + 10), pg_temp.u(b * 100), 'Cat' from generate_series(1, 2) b;
insert into public.suppliers (id, business_id, name) select pg_temp.u(b * 100 + 40), pg_temp.u(b * 100), 'Sup' from generate_series(1, 2) b;
insert into public.menu_items (id, business_id, category_id, name, stock_count) select pg_temp.u(b * 100 + 20 + i), pg_temp.u(b * 100), pg_temp.u(b * 100 + 10), 'Item' || i, 7 from generate_series(1, 2) b, generate_series(0, 1) i;
insert into public.inventory_locations (id, business_id, name) select pg_temp.u(b * 100 + 30 + i), pg_temp.u(b * 100), 'Loc' || i from generate_series(1, 2) b, generate_series(0, 1) i;
insert into public.modifier_groups (id, business_id, key, label) select pg_temp.u(b * 100 + 50), pg_temp.u(b * 100), 'size', 'Size' from generate_series(1, 2) b;
insert into public.rooms (id, business_id, name, is_main, chat_theme_id) select pg_temp.u(b * 100 + 80 + i), pg_temp.u(b * 100), 'Room' || i, i = 0, 1 from generate_series(1, 2) b, generate_series(0, 1) i;
insert into public.tables (id, business_id, label, qr_token) select pg_temp.u(b * 100 + 60), pg_temp.u(b * 100), 'T1', 'qr280-' || b from generate_series(1, 2) b;
insert into public.custom_roles (id, business_id, name) select pg_temp.u(b * 100 + 70), pg_temp.u(b * 100), 'Role' from generate_series(1, 2) b;
insert into public.employees (id, business_id, user_id, status) select pg_temp.u(b * 100 + 95), pg_temp.u(b * 100), pg_temp.u(3 + b), 'accepted' from generate_series(1, 2) b;
insert into public.messages (id, room_id, user_id, body) select pg_temp.u(b * 100 + 90), pg_temp.u(b * 100 + 80), pg_temp.u(b), 'hola' from generate_series(1, 2) b;
set local session_replication_role = origin;

-- ───────── A. owner A with B's ids is refused ─────────
select pg_temp.login(1);
select pg_temp.err(pg_temp.q(q), 'row-level security', 'A refused: ' || n) from (values
  ('photo on B item', $q$insert into public.menu_item_photos (menu_item_id, business_id, url) values ({220}, {100}, 'x')$q$),
  ('stock row, B item', $q$insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values ({100}, {220}, {130}, 999)$q$),
  ('stock row, B location', $q$insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values ({100}, {120}, {230}, 999)$q$),
  ('movement on B item', $q$insert into public.stock_movements (menu_item_id, business_id, delta) values ({220}, {100}, 5)$q$),
  ('cost on B item', $q$insert into public.menu_item_costs (menu_item_id, business_id, cost_cents) values ({220}, {100}, 1)$q$),
  ('item in B category', $q$insert into public.menu_items (business_id, category_id, name) values ({100}, {210}, 'n')$q$),
  ('item with B supplier', $q$insert into public.menu_items (business_id, category_id, name, supplier_id) values ({100}, {110}, 'n', {240})$q$),
  ('B modifier group on own item', $q$insert into public.menu_item_modifier_groups (menu_item_id, modifier_group_id) values ({120}, {250})$q$),
  ('B waiter on own table', $q$insert into public.table_waiters (table_id, employee_id) values ({160}, {295})$q$),
  ('B custom role', $q$insert into public.employees (business_id, user_id, custom_role_id, status) values ({100}, {3}, {270}, 'accepted')$q$),
  ('offer into B room', $q$insert into public.offers (business_id, room_id, title) values ({100}, {280}, 'o')$q$),
  ('sub-room under B room', $q$insert into public.rooms (business_id, parent_room_id, name, chat_theme_id) values ({100}, {280}, 's', 1)$q$),
  ('ban in B room under own business', $q$insert into public.bans (business_id, room_id, user_id, banned_by) values ({100}, {280}, {4}, {1})$q$),
  ('ban on B business through own room', $q$insert into public.bans (business_id, room_id, user_id, banned_by) values ({200}, {180}, {4}, {1})$q$),
  ('mod log into B business', $q$insert into public.moderation_logs (business_id, room_id, actor_id, target_id, action) values ({200}, {180}, {1}, {4}, 'ban')$q$),
  ('pin B message in own room', $q$insert into public.pinned_messages (room_id, message_id, pinned_by) values ({180}, {290}, {1})$q$)
) v(n, q);

-- ───────── A. owner A with own ids works ─────────
select pg_temp.noerr(pg_temp.q(q), 'A own: ' || n) from (values
  ('photo', $q$insert into public.menu_item_photos (menu_item_id, business_id, url) values ({120}, {100}, 'x')$q$),
  ('stock row', $q$insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values ({100}, {120}, {130}, 3)$q$),
  ('stock update', $q$update public.stock_by_location set qty = 4 where menu_item_id = {120} and location_id = {130}$q$),
  ('stock upsert', $q$insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values ({100}, {120}, {130}, 5) on conflict (menu_item_id, location_id) do update set qty = excluded.qty$q$),
  ('movement', $q$insert into public.stock_movements (menu_item_id, business_id, delta, reason, created_by) values ({120}, {100}, 5, 'r', {1})$q$),
  ('cost upsert (insert)', $q$insert into public.menu_item_costs (menu_item_id, business_id, cost_cents) values ({120}, {100}, 1) on conflict (menu_item_id) do update set cost_cents = excluded.cost_cents$q$),
  ('cost upsert (update)', $q$insert into public.menu_item_costs (menu_item_id, business_id, cost_cents) values ({120}, {100}, 2) on conflict (menu_item_id) do update set cost_cents = excluded.cost_cents$q$),
  ('item with own category and supplier', $q$insert into public.menu_items (business_id, category_id, name, supplier_id) values ({100}, {110}, 'n', {140})$q$),
  ('item update stock', $q$update public.menu_items set stock_count = 5 where id = {121}$q$),
  ('modifier group', $q$insert into public.menu_item_modifier_groups (menu_item_id, modifier_group_id) values ({120}, {150})$q$),
  ('waiter', $q$insert into public.table_waiters (table_id, employee_id) values ({160}, {195})$q$),
  ('employee with own role', $q$insert into public.employees (business_id, user_id, custom_role_id, status) values ({100}, {3}, {170}, 'accepted')$q$),
  ('offer in own room', $q$insert into public.offers (business_id, room_id, title) values ({100}, {180}, 'o')$q$),
  ('offer without room', $q$insert into public.offers (business_id, title) values ({100}, 'o2')$q$),
  ('offer status update', $q$update public.offers set status = 'paused' where business_id = {100}$q$),
  ('room', $q$insert into public.rooms (business_id, name, chat_theme_id) values ({100}, 'n', 1)$q$),
  ('room theme update', $q$update public.rooms set chat_theme_id = 2 where id = {180}$q$),
  ('room ban (expel: room only)', $q$insert into public.bans (room_id, user_id, banned_by) values ({180}, {4}, {1})$q$),
  ('business ban', $q$insert into public.bans (business_id, user_id, banned_by) values ({100}, {5}, {1})$q$),
  ('mod log', $q$insert into public.moderation_logs (business_id, room_id, actor_id, target_id, action) values ({100}, {180}, {1}, {4}, 'ban')$q$),
  ('same message pinned in two own rooms', $q$insert into public.pinned_messages (room_id, message_id, pinned_by) values ({180}, {190}, {1}), ({181}, {190}, {1})$q$)
) v(n, q);
-- updates that would move a reference to B
select pg_temp.err(pg_temp.q(q), 'row-level security', 'A refused (update): ' || n) from (values
  ('stock row to B item', $q$update public.stock_by_location set menu_item_id = {220} where menu_item_id = {120}$q$),
  ('cost row to B item', $q$update public.menu_item_costs set menu_item_id = {220} where menu_item_id = {120}$q$),
  ('item to B category', $q$update public.menu_items set category_id = {210} where id = {121}$q$),
  ('room under B room', $q$update public.rooms set parent_room_id = {280} where id = {181}$q$)
) v(n, q);

-- menu_items.supplier_id has no UPDATE grant for authenticated (before 280 too): documented, not changed here
select pg_temp.err(pg_temp.q($q$update public.menu_items set supplier_id = {140} where id = {121}$q$), 'permission denied', 'unchanged: supplier_id is not updatable by the client');

-- inventory functions
select pg_temp.noerr(pg_temp.q($q$select public.inventory_set_location_qty({100}, {120}, {130}, 9)$q$), 'fn own: set qty');
select pg_temp.noerr(pg_temp.q($q$select public.inventory_transfer({100}, {120}, {130}, {131}, 2)$q$), 'fn own: transfer');
select pg_temp.err(pg_temp.q(q), '42501', 'fn refused: ' || n) from (values
  ('set qty on B item', $q$select public.inventory_set_location_qty({100}, {220}, {130}, 9)$q$),
  ('set qty on B location', $q$select public.inventory_set_location_qty({100}, {120}, {230}, 9)$q$),
  ('transfer B item', $q$select public.inventory_transfer({100}, {220}, {130}, {131}, 1)$q$),
  ('transfer to B location', $q$select public.inventory_transfer({100}, {120}, {130}, {230}, 1)$q$),
  ('transfer from B location', $q$select public.inventory_transfer({100}, {120}, {230}, {130}, 1)$q$)
) v(n, q);
reset role;
select pg_temp.chk((select stock_count = 9 from public.menu_items where id = pg_temp.u(120)), 'sum: own item total = its rows (7 + 2)');
select pg_temp.chk((select stock_count = 7 from public.menu_items where id = pg_temp.u(220)), 'sum: B item untouched by A');
-- defence in depth: a foreign row that already existed (written without RLS) is not added
insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values (pg_temp.u(100), pg_temp.u(221), pg_temp.u(130), 500);
select pg_temp.chk((select stock_count = 0 from public.menu_items where id = pg_temp.u(221)), 'sum: a row of another business is not counted');

-- the invited employee still accepts (UPDATE re-checks the row, custom role included)
set local session_replication_role = replica;
update public.employees set status = 'pending', custom_role_id = pg_temp.u(170) where id = pg_temp.u(195);
set local session_replication_role = origin;
select pg_temp.login(4);
select pg_temp.noerr(pg_temp.q($q$update public.employees set status = 'accepted' where id = {195}$q$), 'employee with a custom role accepts the invitation');
reset role;

-- service_role
select pg_temp.svc();
select pg_temp.noerr(pg_temp.q(q), 'service_role: ' || n) from (values
  ('photo', $q$insert into public.menu_item_photos (menu_item_id, business_id, url) values ({220}, {100}, 's')$q$),
  ('stock row', $q$insert into public.stock_by_location (business_id, menu_item_id, location_id, qty) values ({100}, {220}, {130}, 1)$q$),
  ('movement', $q$insert into public.stock_movements (menu_item_id, business_id, delta) values ({220}, {100}, 1)$q$),
  ('cost', $q$insert into public.menu_item_costs (menu_item_id, business_id, cost_cents) values ({221}, {100}, 1)$q$),
  ('offer', $q$insert into public.offers (business_id, room_id, title) values ({100}, {280}, 's')$q$)
) v(n, q);
reset role;

-- ───────── B. radius ─────────
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q($q$update public.businesses set geofence_radius_m = 40, radius_m = 40, latitude = 1, longitude = 1 where id = {100}$q$), 'radius: location + radius within the cap');
select pg_temp.err(pg_temp.q(q), 'exceeds', 'radius refused: ' || n) from (values
  ('geofence over cap', $q$update public.businesses set geofence_radius_m = 500 where id = {100}$q$),
  ('NULL geofence + big radius_m', $q$update public.businesses set geofence_radius_m = null, radius_m = 5000 where id = {100}$q$),
  ('insert NULL geofence + big radius_m', $q$insert into public.businesses (owner_id, name, slug, radius_m, geofence_radius_m) values ({1}, 'x', 'bar-280-x', 5000, null)$q$)
) v(n, q);
select pg_temp.noerr(pg_temp.q($q$insert into public.businesses (owner_id, name, slug, radius_m, status, plan) values ({1}, 'reg', 'bar-280-reg', 100, 'pending_verification', 'free')$q$), 'radius: registration insert (radius_m 100, geofence by default) still works');
select pg_temp.noerr(pg_temp.q($q$update public.businesses set radius_m = 5000 where id = {100}$q$), 'radius: radius_m alone is overridden by the geofence');
select pg_temp.chk((select radius_m = 40 and geofence_radius_m = 40 from public.businesses where id = pg_temp.u(100)), 'radius: stays at 40');
select pg_temp.err(pg_temp.q(q), 'row-level security', 'request refused: ' || n) from (values
  ('inserted approved', $q$insert into public.radius_increase_requests (business_id, requested_by, requested_radius_m, reason, status) values ({100}, {1}, 500, 'r', 'approved')$q$),
  ('inserted with reviewer', $q$insert into public.radius_increase_requests (business_id, requested_by, requested_radius_m, reason, reviewed_by) values ({100}, {1}, 500, 'r', {3})$q$),
  ('inserted with review date', $q$insert into public.radius_increase_requests (business_id, requested_by, requested_radius_m, reason, reviewed_at) values ({100}, {1}, 500, 'r', now())$q$)
) v(n, q);
select pg_temp.noerr(pg_temp.q($q$insert into public.radius_increase_requests (id, business_id, requested_by, current_radius_m, requested_radius_m, reason) values ({300}, {100}, {1}, 40, 200, 'terrace')$q$), 'request: the owner asks (pending)');
reset role;
-- an "approved" row not reviewed by an admin does not count
insert into public.radius_increase_requests (business_id, requested_radius_m, reason, status, reviewed_by) values (pg_temp.u(100), 900, 'forged', 'approved', pg_temp.u(1));
select pg_temp.login(1);
select pg_temp.err(pg_temp.q($q$update public.businesses set geofence_radius_m = 900 where id = {100}$q$), 'exceeds', 'radius refused: approved row reviewed by a non-admin');
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q($q$update public.radius_increase_requests set status = 'approved', reviewed_by = {3}, reviewed_at = now() where id = {300}$q$), 'request: an admin approves');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q($q$update public.businesses set geofence_radius_m = 200, radius_m = 200 where id = {100}$q$), 'radius: owner applies the approved 200');
select pg_temp.err(pg_temp.q($q$update public.businesses set geofence_radius_m = 201 where id = {100}$q$), 'exceeds', 'radius refused: above the approved value');
reset role;
-- a venue already above the cap with no valid grant keeps saving its location, but cannot grow
set local session_replication_role = replica;
update public.businesses set radius_m = 300, geofence_radius_m = 300 where id = pg_temp.u(200);
set local session_replication_role = origin;
select pg_temp.login(2);
select pg_temp.noerr(pg_temp.q($q$update public.businesses set geofence_radius_m = 300, radius_m = 300, latitude = 2, longitude = 2 where id = {200}$q$), 'radius: existing larger venue saves without increasing');
select pg_temp.err(pg_temp.q($q$update public.businesses set geofence_radius_m = 301 where id = {200}$q$), 'exceeds', 'radius refused: existing larger venue cannot grow');
reset role;

select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR:|FATAL|psql:" | head -30
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
