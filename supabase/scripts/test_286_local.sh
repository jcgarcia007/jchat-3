#!/usr/bin/env bash
# Prueba LOCAL de la migración 286 (seguridad L4-1): disputas, permisos sobrantes, proveedor de artículo, nombre del empleado en el recibo.
# TODO dentro de UNA transacción que termina en ROLLBACK (258…285 se aplican dentro). Orden:
#   (a) base actual (258…285): se ve el problema (disputa ajena con status/refund fijados, anon lee security_logs, sin UPDATE de supplier_id)
#   (b) 286 aplicada: casos que pasan y casos que deben fallar
#   (c) 286 dos veces, rollback de 286 (vuelve exactamente al estado (a)) y 286 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_286_local.sh      (SHOW_ACL=1 imprime los privilegios antes y después)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M6="$ROOT/supabase/migrations/286_l4_disputes_grants_supplier_receipt_name.sql"
R6="$ROOT/supabase/rollbacks/286_l4_disputes_grants_supplier_receipt_name_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=285'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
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
create function pg_temp.noerr(q text, n text) returns void language plpgsql as $$
declare k bigint;
begin
  execute q;
  get diagnostics k = row_count;
  insert into t_out values (k > 0, n || case when k > 0 then '' else ' (0 rows)' end);
exception when others then
  insert into t_out values (false, n || ' [' || sqlerrm || ']');
end $$;
-- informative: records what happened, never fails
create function pg_temp.info(q text, n text) returns void language plpgsql as $$
begin
  execute q;
  insert into t_out values (true, 'INFO ' || n || ': allowed');
exception when others then
  insert into t_out values (true, 'INFO ' || n || ': refused [' || left(sqlerrm, 80) || ']');
end $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2860000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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
create function pg_temp.anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  perform set_config('role', 'anon', true);
end $$;
create function pg_temp.back() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
end $$;
grant execute on all functions in schema pg_temp to public;
create function pg_temp.run_mig(sql text, n text) returns void language plpgsql as $$
begin
  execute sql;
  insert into t_out values (true, n);
exception when others then
  insert into t_out values (false, n || ' [' || left(sqlerrm, 220) || ']');
end $$;
grant execute on all functions in schema pg_temp to public;

create function pg_temp.svc() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('role', 'service_role', true);
end $$;
create function pg_temp.zero(q text, n text) returns void language plpgsql as $$
declare k bigint;
begin
  execute q;
  get diagnostics k = row_count;
  insert into t_out values (k = 0, n || ' (rows: ' || k || ')');
exception when others then
  insert into t_out values (false, n || ' [' || sqlerrm || ']');
end $$;
grant execute on all functions in schema pg_temp to public;
-- snapshot of the privileges 286 touches (tables + the supplier_id column), as plain text rows
create function pg_temp.acl_snapshot() returns table (line text) language sql as $$
  select c.relname || '|' || case when a.grantee = 0 then 'public' else a.grantee::regrole::text end || '|' || a.privilege_type
    from pg_class c cross join lateral aclexplode(c.relacl) a
   where c.oid in ('public.security_logs'::regclass, 'public.admin_roles'::regclass, 'public.disputes'::regclass)
     and (a.grantee = 0 or a.grantee::regrole::text in ('anon', 'authenticated'))
  union all
  select 'menu_items.supplier_id|' || a.grantee::regrole::text || '|' || a.privilege_type
    from pg_attribute t cross join lateral aclexplode(t.attacl) a
   where t.attrelid = 'public.menu_items'::regclass and t.attname = 'supplier_id'
$$;
grant execute on all functions in schema pg_temp to public;
-- The 245 baseline lists REFERENCES/TRIGGER/TRUNCATE for authenticated on admin_roles and for anon on security_logs; the local container may not have them
-- (it depends on how it was built). They are granted here so the test covers the worst case; production is what Planning measures with the report query.
grant references, trigger, truncate on public.admin_roles to authenticated;
grant references, trigger, truncate, maintain on public.security_logs to anon;
create temp table t_acl_a on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_acl_a to public;

-- Users: 1 owner of 500 · 2 owner of 501 · 3 customer (order 900) · 4 other customer · 5 platform admin · 6 employee of 500 · 7 employee of 501
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u286' || n || '@example.com' from generate_series(1, 7) n;
insert into public.users (id, username) select pg_temp.u(n), 'u286_' || n from generate_series(1, 7) n on conflict (id) do nothing;
set local session_replication_role = replica;
insert into public.admin_roles (user_id, role) values (pg_temp.u(5), 'super_admin');
insert into public.businesses (id, owner_id, name, slug, status, is_active) values
  (pg_temp.u(500), pg_temp.u(1), 'Bar 286', 'bar-286', 'active', true),
  (pg_temp.u(501), pg_temp.u(2), 'Other 286', 'other-286', 'active', true);
insert into public.employees (id, business_id, user_id, role, status, receipt_display_name) values
  (pg_temp.u(800), pg_temp.u(500), pg_temp.u(6), 'staff', 'active', 'Old Name'),
  (pg_temp.u(801), pg_temp.u(501), pg_temp.u(7), 'staff', 'active', 'Other Old');
insert into public.menu_categories (id, business_id, name) values (pg_temp.u(810), pg_temp.u(500), 'c500'), (pg_temp.u(811), pg_temp.u(501), 'c501');
insert into public.menu_items (id, business_id, category_id, name) values
  (pg_temp.u(820), pg_temp.u(500), pg_temp.u(810), 'item500'), (pg_temp.u(821), pg_temp.u(501), pg_temp.u(811), 'item501');
insert into public.suppliers (id, business_id, name) values (pg_temp.u(830), pg_temp.u(500), 's500'), (pg_temp.u(831), pg_temp.u(501), 's501');
insert into public.orders (id, business_id, user_id, status, total_cents) values
  (pg_temp.u(900), pg_temp.u(500), pg_temp.u(3), 'delivered', 1000),
  (pg_temp.u(901), pg_temp.u(500), null,         'delivered', 1000),
  (pg_temp.u(902), pg_temp.u(501), pg_temp.u(4), 'delivered', 1000);
set local session_replication_role = origin;

-- ═══════════════ (a) base actual (258…285), sin 286 ═══════════════
select pg_temp.login(4);
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, status, reason, resolution, refund_id, amount_cents, escalated_at) values ({950}, {900}, {4}, ''resolved'', ''x'', ''approved'', ''re_fake'', 999, now())'), '(a) today: user 4 opens a dispute on an order that is not theirs, fixing status/resolution/refund_id/amount_cents/escalated_at (the problem)');
select pg_temp.back();
select pg_temp.chk((select status = 'resolved' and refund_id = 're_fake' and amount_cents = 999 and escalated_at is not null from public.disputes where id = pg_temp.u(950)), '(a) today: the forged values were stored as sent');
select pg_temp.chk(has_table_privilege('anon', 'public.security_logs', 'select'), '(a) today: anon has SELECT on security_logs');
select pg_temp.chk(has_table_privilege('authenticated', 'public.admin_roles', 'truncate') and has_table_privilege('authenticated', 'public.admin_roles', 'references') and has_table_privilege('authenticated', 'public.admin_roles', 'trigger'), '(a) today: authenticated keeps TRUNCATE/REFERENCES/TRIGGER on admin_roles');
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {820}'), 'permission denied', '(a) today: the owner cannot assign a supplier (no UPDATE on supplier_id), the functional bug');
select pg_temp.err(pg_temp.q('update public.employees set receipt_display_name = ''X'' where id = {800}'), 'permission denied', '(a) today: the owner cannot change receipt_display_name with employees.update, the functional bug');
select pg_temp.back();
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('owner_set_employee_receipt_name', 'order_belongs_to_user', 'disputes_client_insert_guard')), '(a) none of the new functions exists yet');
delete from public.disputes where id = pg_temp.u(950);
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M6"; printf '\n$wrap$, %s);\n' "'286 applies on the current base'"
cat "$M6"
cat <<'SQL'
-- ═══════════════ (b) 286 aplicada ═══════════════
-- 2. disputes
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({951}, {900}, {3}, ''charged twice'')'), '(b) disputes: the customer opens a dispute on THEIR order (normal path: order_id, opened_by, reason)');
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason, description) values ({952}, {900}, {3}, ''late'', ''details'')'), '(b) disputes: ... with a description');
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, status, reason, resolution, refund_id, amount_cents, escalated_at) values ({953}, {900}, {3}, ''resolved'', ''x'', ''approved'', ''re_fake'', 999, now())'), '(b) disputes: own order, forged columns are accepted but neutralised (see next check)');
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({954}, {900}, {4}, ''x'')'), 'row-level security', '(b) disputes: user 3 writing opened_by = user 4 is refused');
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({955}, {901}, {3}, ''x'')'), 'row-level security', '(b) disputes: a guest order (user_id null) is nobody''s: refused');
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({957}, {902}, {3}, ''x'')'), 'row-level security', '(b) disputes: an order of another customer is refused');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({956}, {900}, {4}, ''x'')'), 'row-level security', '(b) disputes: user 4 (opened_by = themselves) on an order that is not theirs is refused');
select pg_temp.back();
select pg_temp.chk((select status = 'open' and resolution is null and refund_id is null and amount_cents is null and escalated_at is null from public.disputes where id = pg_temp.u(953)), '(b) disputes: status forced to open and resolution/refund_id/amount_cents/escalated_at left NULL');
select pg_temp.chk((select status = 'open' and description = 'details' and reason = 'late' from public.disputes where id = pg_temp.u(952)), '(b) disputes: reason/description keep what the user wrote');
select pg_temp.anon();
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({958}, {900}, {3}, ''x'')'), 'permission denied', '(b) disputes: anon cannot insert');
select pg_temp.back();
select pg_temp.svc();
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, status, reason, refund_id, amount_cents) values ({959}, {900}, {3}, ''escalated'', ''server'', ''re_ok'', 500)'), '(b) disputes: service_role is not touched by the guard (server paths keep working)');
select pg_temp.back();
select pg_temp.chk((select status = 'escalated' and refund_id = 're_ok' and amount_cents = 500 from public.disputes where id = pg_temp.u(959)), '(b) disputes: the service_role row keeps its values');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('update public.disputes set status = ''rejected'', resolution = ''no'' where id = {951}'), '(b) disputes: the business owner still resolves (UPDATE status/resolution)');
select pg_temp.chk((select count(*) >= 3 from public.disputes where order_id = pg_temp.u(900)), '(b) disputes: the owner still reads the disputes of their orders');
select pg_temp.back();
select pg_temp.login(2);
select pg_temp.zero(pg_temp.q('update public.disputes set status = ''rejected'' where id = {952}'), '(b) disputes: the owner of ANOTHER business does not touch it');
select pg_temp.chk((select count(*) = 0 from public.disputes where order_id = pg_temp.u(900)), '(b) disputes: ... nor read it');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.chk((select count(*) >= 3 from public.disputes where opened_by = pg_temp.u(3)), '(b) disputes: the customer reads their own disputes');
select pg_temp.back();
-- 3. permisos
select pg_temp.chk(not has_table_privilege('anon', 'public.security_logs', 'select') and not has_table_privilege('anon', 'public.security_logs', 'truncate') and not has_table_privilege('anon', 'public.security_logs', 'references'), '(b) grants: anon has nothing on security_logs');
select pg_temp.anon();
select pg_temp.err('select count(*) from public.security_logs', 'permission denied', '(b) grants: anon reading security_logs is refused');
select pg_temp.back();
select pg_temp.chk(has_table_privilege('authenticated', 'public.admin_roles', 'select')
  and not has_table_privilege('authenticated', 'public.admin_roles', 'insert') and not has_table_privilege('authenticated', 'public.admin_roles', 'update')
  and not has_table_privilege('authenticated', 'public.admin_roles', 'delete') and not has_table_privilege('authenticated', 'public.admin_roles', 'truncate')
  and not has_table_privilege('authenticated', 'public.admin_roles', 'references') and not has_table_privilege('authenticated', 'public.admin_roles', 'trigger')
  and not has_table_privilege('authenticated', 'public.admin_roles', 'maintain'), '(b) grants: authenticated keeps ONLY select on admin_roles');
select pg_temp.chk(not has_any_column_privilege('authenticated', 'public.admin_roles', 'update'), '(b) grants: no column-level UPDATE on admin_roles either');
select pg_temp.chk(not has_table_privilege('anon', 'public.admin_roles', 'select'), '(b) grants: anon still has nothing on admin_roles (285)');
select pg_temp.login(5);
select pg_temp.noerr('select count(*) from public.admin_roles', '(b) grants: a platform admin still reads admin_roles');
select pg_temp.noerr('select count(*) from public.security_logs', '(b) grants: a platform admin still reads security_logs');
select pg_temp.chk(public.is_platform_admin(), '(b) grants: is_platform_admin() still true for the admin');
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({7}, ''ops_admin'')'), '(b) grants: admin_grant_role (284, SECURITY DEFINER) still works without table privileges');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.chk((select count(*) = 0 from public.admin_roles), '(b) grants: a normal user still sees no admin_roles rows (RLS)');
select pg_temp.err('truncate public.admin_roles', 'permission denied', '(b) grants: authenticated cannot truncate admin_roles');
select pg_temp.err('update public.admin_roles set role = ''super_admin''', 'permission denied', '(b) grants: authenticated cannot update admin_roles');
select pg_temp.back();
-- 4. proveedor
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {820}'), '(b) supplier: the owner assigns a supplier of their own business');
select pg_temp.err(pg_temp.q('update public.menu_items set supplier_id = {831} where id = {820}'), 'row-level security', '(b) supplier: a supplier of ANOTHER business is refused (l1 same business update)');
select pg_temp.noerr(pg_temp.q('update public.menu_items set supplier_id = null where id = {820}'), '(b) supplier: the owner clears the supplier');
select pg_temp.noerr(pg_temp.q('update public.menu_items set supplier_id = {830} where id in ({820}) and business_id = {500}'), '(b) supplier: the exact statement the web sends (.in(ids).eq(business_id))');
select pg_temp.zero(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {821}'), '(b) supplier: the item of ANOTHER business is not touched');
select pg_temp.err(pg_temp.q('update public.menu_items set sort = 5 where id = {820}'), 'permission denied', '(b) supplier: no other column was opened (sort still refused)');
select pg_temp.err(pg_temp.q('insert into public.menu_items (business_id, category_id, name, supplier_id) values ({500}, {810}, ''x'', {831})'), 'row-level security', '(b) supplier: INSERT with a foreign supplier is still refused');
select pg_temp.noerr(pg_temp.q('insert into public.menu_items (business_id, category_id, name, supplier_id) values ({500}, {810}, ''ok'', {830})'), '(b) supplier: INSERT with an own supplier works (create-item form)');
select pg_temp.back();
select pg_temp.login(2);
select pg_temp.zero(pg_temp.q('update public.menu_items set supplier_id = {831} where id = {820}'), '(b) supplier: the owner of another business cannot assign on this item');
select pg_temp.back();
select pg_temp.login(6);
select pg_temp.zero(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {820}'), '(b) supplier: staff (not the owner) does not assign');
select pg_temp.back();
select pg_temp.anon();
select pg_temp.err(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {820}'), 'permission denied', '(b) supplier: anon cannot');
select pg_temp.back();
select pg_temp.chk((select supplier_id = pg_temp.u(830) from public.menu_items where id = pg_temp.u(820)), '(b) supplier: the item ends with the own supplier');
-- 5. nombre en el recibo
select pg_temp.login(1);
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), '  Maria G.  ')) = 'Maria G.', '(b) receipt: the owner sets the name (trimmed, returned)');
select pg_temp.back();
select pg_temp.chk((select receipt_display_name = 'Maria G.' from public.employees where id = pg_temp.u(800)), '(b) receipt: stored');
select pg_temp.login(1);
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), 'José Ñuñez 😀')) = 'José Ñuñez 😀', '(b) receipt: accents and emoji are fine');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), repeat('a', 40))) = repeat('a', 40), '(b) receipt: 40 characters is the limit and is allowed');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, repeat(''a'', 41))'), 'receipt_name_too_long', '(b) receipt: 41 characters are refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\nria'')'), 'receipt_name_invalid_chars', '(b) receipt: newline refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\tria'')'), 'receipt_name_invalid_chars', '(b) receipt: tab refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\x1bria'')'), 'receipt_name_invalid_chars', '(b) receipt: ESC (0x1b) refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\x7fria'')'), 'receipt_name_invalid_chars', '(b) receipt: DEL (0x7f) refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\u0085ria'')'), 'receipt_name_invalid_chars', '(b) receipt: C1 control (0x85) refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma​ria'')'), 'receipt_name_invalid_chars', '(b) receipt: zero-width space refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma‮ria'')'), 'receipt_name_invalid_chars', '(b) receipt: right-to-left override refused');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma ria'')'), 'receipt_name_invalid_chars', '(b) receipt: line separator refused');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), '   ')) is null, '(b) receipt: blank clears the name (NULL, the JChat name is used)');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), null)) is null, '(b) receipt: null clears the name');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), 'Final Name')) = 'Final Name', '(b) receipt: set again');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({801}, ''Hijack'')'), 'forbidden', '(b) receipt: the owner cannot rename an employee of ANOTHER business');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({999}, ''Ghost'')'), 'forbidden', '(b) receipt: an unknown employee id is refused (same error as not-yours)');
select pg_temp.err(pg_temp.q('update public.employees set receipt_display_name = ''x'' where id = {800}'), 'permission denied', '(b) receipt: the table grants were NOT widened (direct update still refused)');
select pg_temp.back();
select pg_temp.login(6);
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''Self'')'), 'forbidden', '(b) receipt: the employee cannot rename themselves');
select pg_temp.back();
select pg_temp.login(2);
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''Other owner'')'), 'forbidden', '(b) receipt: the owner of another business cannot');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''Customer'')'), 'forbidden', '(b) receipt: a customer cannot');
select pg_temp.back();
select pg_temp.login(5);
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''Admin'')'), 'forbidden', '(b) receipt: owner only (a platform admin who is not the owner cannot)');
select pg_temp.back();
select pg_temp.anon();
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''Anon'')'), 'permission denied', '(b) receipt: anon cannot execute');
select pg_temp.back();
select pg_temp.chk((select receipt_display_name = 'Final Name' from public.employees where id = pg_temp.u(800)), '(b) receipt: every refused attempt left the stored name as it was');
select pg_temp.chk((select receipt_display_name = 'Other Old' from public.employees where id = pg_temp.u(801)), '(b) receipt: the other business employee was never touched');
select pg_temp.chk(has_function_privilege('authenticated', 'public.owner_set_employee_receipt_name(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.owner_set_employee_receipt_name(uuid,text)', 'execute')
  and (select prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.owner_set_employee_receipt_name(uuid,text)'::regprocedure), '(b) receipt: SECURITY DEFINER, search_path empty, execute for authenticated only');
select pg_temp.chk(not has_function_privilege('anon', 'public.order_belongs_to_user(uuid,uuid)', 'execute') and not has_function_privilege('anon', 'public.disputes_client_insert_guard()', 'execute') and not has_function_privilege('authenticated', 'public.disputes_client_insert_guard()', 'execute'), '(b) functions: helpers closed to anon; the guard is not callable by the API roles');
create temp table t_acl_b on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_acl_b to public;

-- ═══════════════ (c) idempotencia y rollback ═══════════════
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M6"; printf '\n$wrap$, %s);\n' "'286 a second time (idempotent)'"
cat "$M6"
printf 'select pg_temp.chk((select count(*) = 1 from pg_policy where polrelid = %s and polname = %s), %s);\n' "'public.disputes'::regclass" "'l4 own order insert'" "'(c) the policy exists once after re-running 286'"
printf 'select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = %s and tgname = %s), %s);\n' "'public.disputes'::regclass" "'trg_disputes_client_insert_guard'" "'(c) the trigger exists once after re-running 286'"
cat "$R6"
cat <<'SQL'
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('owner_set_employee_receipt_name', 'order_belongs_to_user', 'disputes_client_insert_guard')), '(c) rollback: the three functions are gone');
select pg_temp.chk((select count(*) = 0 from pg_policy where polrelid = 'public.disputes'::regclass and polname = 'l4 own order insert') and (select count(*) = 0 from pg_trigger where tgrelid = 'public.disputes'::regclass and tgname = 'trg_disputes_client_insert_guard'), '(c) rollback: policy and trigger of disputes are gone');
select pg_temp.chk(not exists (select 1 from (select line from t_acl_a except select line from pg_temp.acl_snapshot()) x) and not exists (select 1 from (select line from pg_temp.acl_snapshot() except select line from t_acl_a) y), '(c) rollback: privileges are EXACTLY those of the state before 286');
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('update public.menu_items set supplier_id = {830} where id = {820}'), 'permission denied', '(c) rollback: supplier assignment refused again (state before 286)');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.noerr(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({960}, {900}, {4}, ''x'')'), '(c) rollback: the foreign dispute is possible again (state before 286)');
select pg_temp.back();
SQL
cat "$M6"
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from (select line from t_acl_b except select line from pg_temp.acl_snapshot()) x) and not exists (select 1 from (select line from pg_temp.acl_snapshot() except select line from t_acl_b) y), '(c) re-apply after rollback: privileges are EXACTLY those of the 286 state');
select pg_temp.login(4);
select pg_temp.err(pg_temp.q('insert into public.disputes (id, order_id, opened_by, reason) values ({961}, {900}, {4}, ''x'')'), 'row-level security', '(c) re-apply: the foreign dispute is refused again');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), 'Again')) = 'Again', '(c) re-apply: the receipt function works again');
select pg_temp.back();
select 'ACL_BEFORE|' || line from t_acl_a order by 1;
select 'ACL_AFTER|' || line from t_acl_b order by 1;
select 'MD5|' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.proname in ('order_belongs_to_user', 'disputes_client_insert_guard', 'owner_set_employee_receipt_name') order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR:|FATAL|psql:" | head -40
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 /'
if [ -n "${SHOW_ACL:-}" ]; then echo "$OUT" | grep '^ACL_' | sed -e 's/^/  /'; fi
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
