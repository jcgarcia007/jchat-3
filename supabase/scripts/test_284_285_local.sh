#!/usr/bin/env bash
# Prueba LOCAL de las migraciones 284 (aditiva) y 285 (restrictiva) — seguridad L3-3. TODO dentro de UNA transacción que termina en ROLLBACK
# (258…283 se aplican dentro). Cuatro estados, en este orden:
#   (a) base actual (258…283) y web ANTIGUA          → el dueño lee reports directamente
#   (b) 284 aplicada y web ANTIGUA                   → sigue leyendo directo; las funciones nuevas ya funcionan
#   (c) 284 aplicada y web NUEVA, sin la 285         → panel por funciones; lectura directa aún posible (la web nueva funciona sin la 285)
#   (d) 284 + 285 y web NUEVA                        → el dueño ya no lee reporter_id; admin_roles solo por funciones
# Después: 285 dos veces, rollback de 285, rollback de 284 y todo otra vez. Solo contra el contenedor local.
#   bash supabase/scripts/test_284_285_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M4="$ROOT/supabase/migrations/284_security_l3_owner_reports_admin_audit.sql"
M5="$ROOT/supabase/migrations/285_security_l3_revoke_direct_access.sql"
R4="$ROOT/supabase/rollbacks/284_security_l3_owner_reports_admin_audit_rollback.sql"
R5="$ROOT/supabase/rollbacks/285_security_l3_revoke_direct_access_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=283'); do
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
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2840000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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

-- Users: 1 super_admin (admin_roles) · 2 second super_admin · 3 ops_admin · 4 customer · 5 owner of 500 · 6 owner of 501 · 7 reporter · 8 reported
--        9 target of grants · 10 users.role = 'super_admin' WITHOUT admin_roles row
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u284' || n || '@example.com' from generate_series(1, 10) n;
insert into public.users (id, username) select pg_temp.u(n), 'u284_' || n from generate_series(1, 10) n on conflict (id) do nothing;
set local session_replication_role = replica;
update public.users set role = 'super_admin' where id = pg_temp.u(10);
insert into public.admin_roles (user_id, role) values (pg_temp.u(1), 'super_admin'), (pg_temp.u(2), 'super_admin'), (pg_temp.u(3), 'ops_admin');
insert into public.businesses (id, owner_id, name, slug, status, is_active) values
  (pg_temp.u(500), pg_temp.u(5), 'Bar 284', 'bar-284', 'active', true),
  (pg_temp.u(501), pg_temp.u(6), 'Other 284', 'other-284', 'active', true);
insert into public.rooms (id, business_id, name, is_password_protected) values (pg_temp.u(600), pg_temp.u(500), 'main', false);
insert into public.messages (id, room_id, user_id, body) values
  (pg_temp.u(301), pg_temp.u(600), pg_temp.u(8), 'round body'), (pg_temp.u(302), pg_temp.u(600), pg_temp.u(8), 'draw body'), (pg_temp.u(303), pg_temp.u(600), pg_temp.u(8), 'plain body');
-- reports of venue 500: r1 match, r2 ToD round, r3 ToD draw, r4 plain message, r6 match; r5 belongs to venue 501
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, details, status, business_id, snapshot, admin_note) values
  (pg_temp.u(701), pg_temp.u(7), pg_temp.u(8), 'match',   null,            'harassment: secret text', 'secret details', 'pending', pg_temp.u(500), null, 'platform note'),
  (pg_temp.u(702), pg_temp.u(7), pg_temp.u(8), 'message', pg_temp.u(301),  'hate',                    'reporter free',  'pending', pg_temp.u(500), '{"type":"tod_round","metadata":{"category":"spicy","secret":"x"},"body":"round body"}', null),
  (pg_temp.u(703), pg_temp.u(7), pg_temp.u(8), 'message', pg_temp.u(302),  'spam: nope',              null,             'pending', pg_temp.u(500), '{"type":"tod_draw","card_text":{"es":"hola","en":"hi"},"body":"draw body"}', null),
  (pg_temp.u(704), pg_temp.u(7), pg_temp.u(8), 'message', pg_temp.u(303),  'other',                   null,             'pending', pg_temp.u(500), '{"type":"text","body":"plain body"}', null),
  (pg_temp.u(705), pg_temp.u(7), pg_temp.u(8), 'match',   null,            'scam',                    null,             'pending', pg_temp.u(501), null, null),
  (pg_temp.u(706), pg_temp.u(7), pg_temp.u(8), 'match',   null,            'minor',                   null,             'pending', pg_temp.u(500), null, null);
set local session_replication_role = origin;

-- ═══════════════ (a) base actual + web ANTIGUA ═══════════════
select pg_temp.login(5);
select pg_temp.chk((select count(*) = 5 from public.reports where business_id = pg_temp.u(500)), '(a) old web: the owner reads the venue reports straight from the table (5)');
select pg_temp.chk((select count(*) = 5 from public.reports where business_id = pg_temp.u(500) and reporter_id is not null), '(a) old web: reporter_id is readable by the owner today (the problem)');
select pg_temp.back();
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('admin_grant_role','admin_revoke_role','admin_log_business_access')), '(a) none of the new functions exists yet');
select pg_temp.login(1);
select pg_temp.info(pg_temp.q('insert into public.admin_roles (user_id, role) values ({9}, ''ops_admin'')'), '(a) old web: super_admin inserts into admin_roles from the browser');
select pg_temp.info(pg_temp.q('insert into public.security_logs (actor_id, action, target_type, target_id, detail) values ({1}, ''super_admin_silent_access'', ''business'', {500}, ''x'')'), '(a) old web: browser inserts into security_logs');
select pg_temp.back();
SQL
printf 'select pg_temp.run_mig($mig$\n'; cat "$M4"; printf '\n$mig$, %s);\n' "'284 applies on the current base'"
cat "$M4"
cat <<'SQL'
-- ═══════════════ (b) 284 + web ANTIGUA ═══════════════
select pg_temp.login(5);
select pg_temp.chk((select count(*) = 5 from public.reports where business_id = pg_temp.u(500)), '(b) old web: the owner still reads reports directly after 284 (5)');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''verified'')'), '(b) old web: admin_set_business_status still works');
select pg_temp.back();
select pg_temp.chk((select status = 'verified' and verified_by = pg_temp.u(1) and verified_at is not null from public.businesses where id = pg_temp.u(500)), '(b) verified: provenance written');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'business_status_changed' and target_id = pg_temp.u(500) and actor_id = pg_temp.u(1) and detail = 'active -> verified'), '(b) status change logged: actor, business, previous -> new');

-- ═══════════════ (c) 284 + web NUEVA, sin 285 ═══════════════
-- A. owner_business_reports
select pg_temp.login(5);
create temp table t_all on commit drop as select to_jsonb(o) as j, o.id, o.content_type, o.reason_code, o.tod_kind, o.tod_category, o.tod_card_text, o.message_body from public.owner_business_reports(pg_temp.u(500)) o;
create temp table t_match on commit drop as select o.id from public.owner_business_reports(pg_temp.u(500), 'match') o;
create temp table t_tod on commit drop as select o.id, o.tod_kind, o.tod_category, o.tod_card_text from public.owner_business_reports(pg_temp.u(500), 'tod') o;
create temp table t_bad on commit drop as select o.id from public.owner_business_reports(pg_temp.u(500), 'zzz') o;
select pg_temp.back();
select pg_temp.chk((select count(*) = 5 from t_all), '(c) A: all kinds -> the 5 reports of the venue (not the other venue''s)');
select pg_temp.chk((select count(*) = 2 and bool_and(id in (pg_temp.u(701), pg_temp.u(706))) from t_match), '(c) A: kind match -> only the Match reports');
select pg_temp.chk((select count(*) = 2 and bool_and(id in (pg_temp.u(702), pg_temp.u(703))) from t_tod), '(c) A: kind tod -> only rounds and draws (not the plain message)');
select pg_temp.chk((select count(*) = 0 from t_bad), '(c) A: unknown kind -> nothing');
select pg_temp.chk((select bool_and(not j ?| array['reporter_id','details','admin_note','resolution','resolved_by','evidence','snapshot','reason']) from t_all), '(c) A: no reporter, details, notes, resolution, evidence, snapshot or raw reason columns');
select pg_temp.chk((select bool_and(j::text !~ 'secret|reporter free|platform note|nope') from t_all), '(c) A: no free text of the reporter, no platform note, no snapshot extras');
select pg_temp.chk((select reason_code = 'harassment' from t_all where id = pg_temp.u(701)), '(c) A: reason_code is the code only (details after the colon dropped)');
select pg_temp.chk((select reason_code = 'spam' from t_all where id = pg_temp.u(703)), '(c) A: «spam: nope» -> spam');
select pg_temp.chk((select tod_kind = 'tod_round' and tod_category = 'spicy' and tod_card_text is null from t_tod where id = pg_temp.u(702)), '(c) A: round -> kind and category');
select pg_temp.chk((select tod_kind = 'tod_draw' and tod_card_text->>'es' = 'hola' and tod_card_text->>'en' = 'hi' from t_tod where id = pg_temp.u(703)), '(c) A: draw -> card text per language');
select pg_temp.chk((select tod_kind is null and tod_card_text is null and tod_category is null from t_all where id = pg_temp.u(704)), '(c) A: a plain message report has no ToD fields');
select pg_temp.chk((select message_body = 'round body' from t_all where id = pg_temp.u(702)), '(c) A: message body of the reported message');
select pg_temp.login(6);
select pg_temp.chk((select count(*) = 0 from public.owner_business_reports(pg_temp.u(500))), '(c) A: owner of ANOTHER venue gets nothing');
select pg_temp.login(4);
select pg_temp.chk((select count(*) = 0 from public.owner_business_reports(pg_temp.u(500))), '(c) A: a customer gets nothing');
select pg_temp.anon();
select pg_temp.err('select * from public.owner_business_reports(' || quote_literal(pg_temp.u(500)) || ')', 'permission denied', '(c) A: anon cannot execute it');
select pg_temp.back();
select pg_temp.chk(coalesce((select bool_and(prosecdef and not has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute'))
  from pg_proc where proname in ('owner_business_reports','admin_grant_role','admin_revoke_role','admin_log_business_access') having count(*) = 4), false), '(c) all new functions: definer, authenticated yes, anon no');
select pg_temp.chk((select count(*) = 1 from pg_proc where proname = 'owner_business_reports'), '(c) the old one-argument signature is gone (one owner_business_reports only)');
-- owner actions keep working
select pg_temp.login(5);
select pg_temp.noerr(pg_temp.q('select public.match_resolve_report({701}, ''resolved'')'), '(c) A: owner resolves a Match report');
select pg_temp.noerr(pg_temp.q('select public.match_kick({500}, {8}, ''test'')'), '(c) A: owner kicks from Match');
select pg_temp.chk((select count(*) = 5 from public.reports where business_id = pg_temp.u(500)), '(c) new web without 285: direct read still possible (5)');
select pg_temp.back();
select pg_temp.chk((select status = 'resolved' from public.reports where id = pg_temp.u(701)), '(c) A: the report ended resolved');

-- B. admin_grant_role / admin_revoke_role
select pg_temp.login(1);
create temp table t_g on commit drop as select public.admin_grant_role(pg_temp.u(9), 'ops_admin') as id;
select pg_temp.back();
select pg_temp.chk((select g.id = r.id from t_g g join public.admin_roles r on r.user_id = pg_temp.u(9) and r.role = 'ops_admin'), '(c) B: grant creates the row and returns its id');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'admin_role_granted' and actor_id = pg_temp.u(1) and target_id = pg_temp.u(9) and target_type = 'user' and detail = 'ops_admin'), '(c) B: grant logged (actor, affected, role)');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({9}, ''ops_admin'')'), '(c) B: granting again is idempotent');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.admin_roles where user_id = pg_temp.u(9)) and (select count(*) = 1 from public.security_logs where action = 'admin_role_granted' and target_id = pg_temp.u(9)), '(c) B: no duplicate row, no duplicate log');
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('select public.admin_grant_role({9}, ''god'')'), 'invalid_role', '(c) B: role outside the closed list refused');
select pg_temp.err(pg_temp.q('select public.admin_grant_role({9}, null)'), 'invalid_role', '(c) B: null role refused');
select pg_temp.err('select public.admin_grant_role(gen_random_uuid(), ''ops_admin'')', 'not_found', '(c) B: unknown user refused');
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({9}, ''finance_admin'')'), '(c) B: second role for the same person');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.admin_grant_role({9}, ''super_admin'')'), 'forbidden', '(c) B: an ops_admin (platform admin but not super_admin) cannot grant');
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({9}, ''ops_admin'')'), 'forbidden', '(c) B: an ops_admin cannot revoke');
select pg_temp.login(4);
select pg_temp.err(pg_temp.q('select public.admin_grant_role({4}, ''super_admin'')'), 'forbidden', '(c) B: a normal user cannot grant (not even themself)');
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({1}, ''super_admin'')'), 'forbidden', '(c) B: a normal user cannot revoke');
select pg_temp.login(10);
select pg_temp.err(pg_temp.q('select public.admin_grant_role({9}, ''super_admin'')'), 'forbidden', '(c) B: users.role = super_admin WITHOUT an admin_roles row cannot grant');
select pg_temp.anon();
select pg_temp.err(pg_temp.q('select public.admin_grant_role({9}, ''ops_admin'')'), 'permission denied', '(c) B: anon cannot execute grant');
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({9}, ''ops_admin'')'), 'permission denied', '(c) B: anon cannot execute revoke');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_revoke_role({9}, ''ops_admin'')'), '(c) B: super_admin revokes a role');
select pg_temp.back();
select pg_temp.chk((select count(*) = 0 from public.admin_roles where user_id = pg_temp.u(9) and role = 'ops_admin') and (select count(*) = 1 from public.admin_roles where user_id = pg_temp.u(9) and role = 'finance_admin'), '(c) B: only that role was removed');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'admin_role_revoked' and actor_id = pg_temp.u(1) and target_id = pg_temp.u(9) and detail = 'ops_admin'), '(c) B: revoke logged (actor, affected, role)');
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({9}, ''ops_admin'')'), 'not_found', '(c) B: revoking what is not there is an error (the screen must not say «removed»)');
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({1}, ''super_admin'')'), 'invalid_target', '(c) B: cannot revoke yourself');
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({1}, ''ops_admin'')'), 'invalid_target', '(c) B: cannot revoke yourself (any role)');
select pg_temp.noerr(pg_temp.q('select public.admin_revoke_role({2}, ''super_admin'')'), '(c) B: revoking the OTHER super_admin is fine while another remains');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.admin_roles where role = 'super_admin'), '(c) B: exactly one super_admin left (the caller)');
select pg_temp.login(2);
select pg_temp.err(pg_temp.q('select public.admin_revoke_role({1}, ''super_admin'')'), 'forbidden', '(c) B: the revoked super_admin can no longer touch roles (so nobody can empty the platform)');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.admin_roles where role = 'super_admin' and user_id = pg_temp.u(1)), '(c) B: the platform still has a super_admin');
-- put the second one back for the rest
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({2}, ''super_admin'')'), '(c) B: grant super_admin back');
select pg_temp.back();

-- C. acceso silencioso + estado
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_log_business_access({500}, ''  investigating a complaint  '')'), '(c) C1: log business access with a reason');
select pg_temp.noerr(pg_temp.q('select public.admin_log_business_access({500})'), '(c) C1: log business access without a reason');
select pg_temp.err('select public.admin_log_business_access(gen_random_uuid(), ''x'')', 'not_found', '(c) C1: unknown business refused (no log, no access)');
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q('select public.admin_log_business_access({500}, ''ops'')'), '(c) C1: any platform admin can log access');
select pg_temp.login(4);
select pg_temp.err(pg_temp.q('select public.admin_log_business_access({500}, ''x'')'), 'forbidden', '(c) C1: a customer cannot');
select pg_temp.login(5);
select pg_temp.err(pg_temp.q('select public.admin_log_business_access({500}, ''x'')'), 'forbidden', '(c) C1: the owner cannot');
select pg_temp.anon();
select pg_temp.err(pg_temp.q('select public.admin_log_business_access({500}, ''x'')'), 'permission denied', '(c) C1: anon cannot execute it');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'super_admin_silent_access' and actor_id = pg_temp.u(1) and target_id = pg_temp.u(500) and target_type = 'business' and detail = 'investigating a complaint'), '(c) C1: logged with actor, business and trimmed reason');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'super_admin_silent_access' and actor_id = pg_temp.u(1) and detail = 'Silent access by Super Admin.'), '(c) C1: default detail without a reason');
select pg_temp.chk((select count(*) = 3 from public.security_logs where action = 'super_admin_silent_access'), '(c) C1: nothing logged for the refused calls (3 accepted in total)');

select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''suspended'')'), '(c) C2: verified -> suspended');
select pg_temp.back();
select pg_temp.chk((select status = 'suspended' and verified_by = pg_temp.u(1) and verified_at is not null from public.businesses where id = pg_temp.u(500)), '(c) C2: verified_by / verified_at are NOT cleared when leaving verified');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'business_status_changed' and target_id = pg_temp.u(500) and detail = 'verified -> suspended' and actor_id = pg_temp.u(1)), '(c) C2: logged previous -> new');
select pg_temp.login(2);
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''verified'')'), '(c) C2: verified again by another admin');
select pg_temp.back();
select pg_temp.chk((select verified_by = pg_temp.u(2) from public.businesses where id = pg_temp.u(500)), '(c) C2: coming back to verified records the new approver');
select pg_temp.login(4);
select pg_temp.err(pg_temp.q('select public.admin_set_business_status({500}, ''verified'')'), 'not authorized', '(c) C2: a customer is refused as before');
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('select public.admin_set_business_status({500}, ''bogus'')'), 'invalid status', '(c) C2: invalid status refused as before');
select pg_temp.noerr('select public.admin_set_business_status(gen_random_uuid(), ''active'')', '(c) C2: unknown business is still a silent no-op');
select pg_temp.back();
select pg_temp.chk((select count(*) = 0 from public.security_logs where action = 'business_status_changed' and detail like '%-> active' and target_id <> pg_temp.u(500)), '(c) C2: the no-op is not logged');
SQL
cat "$M4"
printf 'select pg_temp.run_mig($mig$\n'; cat "$M5"; printf '\n$mig$, %s);\n' "'285 applies'"
cat "$M5"
cat <<'SQL'
-- ═══════════════ (d) 284 + 285 + web NUEVA ═══════════════
select pg_temp.login(5);
select pg_temp.chk((select count(*) = 0 from public.reports where business_id = pg_temp.u(500)), '(d) the owner can no longer read the reports table (0 rows)');
select pg_temp.chk((select count(*) = 0 from public.reports where reporter_id is not null), '(d) the owner cannot read reporter_id from the API');
create temp table t_d on commit drop as select o.id from public.owner_business_reports(pg_temp.u(500)) o;
select pg_temp.chk((select count(*) = 5 from t_d), '(d) the function still gives the panel its 5 reports');
select pg_temp.noerr(pg_temp.q('select public.match_resolve_report({706}, ''dismissed'')'), '(d) owner resolves a Match report (SECURITY DEFINER, no table policy needed)');
select pg_temp.noerr(pg_temp.q('select public.match_kick({500}, {7}, ''test'')'), '(d) owner kicks from Match');
select pg_temp.back();
select pg_temp.chk((select status = 'dismissed' from public.reports where id = pg_temp.u(706)), '(d) the report ended dismissed');
select pg_temp.login(7);
select pg_temp.chk((select count(*) = 6 from public.reports), '(d) the reporter still reads their own reports (only the owner policy went away)');
select pg_temp.login(1);
select pg_temp.chk((select count(*) = 6 from public.reports), '(d) a platform admin still reads every report');
select pg_temp.err(pg_temp.q('insert into public.admin_roles (user_id, role) values ({9}, ''super_admin'')'), 'permission denied', '(d) super_admin cannot INSERT into admin_roles from the browser');
select pg_temp.err(pg_temp.q('delete from public.admin_roles where user_id = {3}'), 'permission denied', '(d) super_admin cannot DELETE from admin_roles from the browser');
select pg_temp.chk((select count(*) >= 3 from public.admin_roles), '(d) the team list still reads admin_roles (platform admin policy)');
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({9}, ''compliance_admin'')'), '(d) grant works through the function');
select pg_temp.noerr(pg_temp.q('select public.admin_revoke_role({9}, ''compliance_admin'')'), '(d) revoke works through the function');
select pg_temp.noerr(pg_temp.q('select public.admin_log_business_access({500}, ''after 285'')'), '(d) silent-access log works');
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''active'')'), '(d) business status works');
select pg_temp.login(3);
select pg_temp.chk((select count(*) = 1 from public.admin_roles where user_id = pg_temp.u(3)), '(d) isSuperAdmin()/roles.ts: a platform admin reads their own admin_roles row');
select pg_temp.login(4);
select pg_temp.chk((select count(*) = 0 from public.admin_roles), '(d) a customer sees no admin_roles rows');
select pg_temp.anon();
select pg_temp.err('select * from public.admin_roles', 'permission denied', '(d) anon has no access to admin_roles any more');
select pg_temp.back();
select pg_temp.chk(not has_table_privilege('authenticated', 'public.admin_roles', 'insert') and not has_table_privilege('authenticated', 'public.admin_roles', 'delete') and has_table_privilege('authenticated', 'public.admin_roles', 'select') and not has_table_privilege('anon', 'public.admin_roles', 'select'), '(d) table privileges: authenticated select only, anon none');
select pg_temp.chk((select count(*) = 0 from pg_policies where schemaname = 'public' and tablename = 'reports' and policyname = 'reports_read_owner'), '(d) reports_read_owner is gone');
select pg_temp.chk((select count(*) = 4 from pg_policies where schemaname = 'public' and tablename = 'reports'), '(d) the other 4 reports policies remain (read_own, create, admin read, admin update)');

-- ═══════════════ rollbacks ═══════════════
SQL
cat "$R5"
cat <<'SQL'
select pg_temp.login(5);
select pg_temp.chk((select count(*) > 0 from public.reports where business_id = pg_temp.u(500)), 'rollback 285: the owner policy is back (old web works again)');
select pg_temp.back();
select pg_temp.chk(has_table_privilege('authenticated', 'public.admin_roles', 'insert') and has_table_privilege('authenticated', 'public.admin_roles', 'delete') and has_table_privilege('anon', 'public.admin_roles', 'select'), 'rollback 285: admin_roles privileges as before');
SQL
cat "$R5" "$M5"
cat "$R4"
cat <<'SQL'
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('admin_grant_role','admin_revoke_role','admin_log_business_access')), 'rollback 284: the three new functions are gone');
select pg_temp.chk((select count(*) = 1 and bool_and(pronargs = 1) from pg_proc where proname = 'owner_business_reports'), 'rollback 284: the one-argument owner_business_reports is back');
select pg_temp.chk((select count(*) = 1 from pg_proc where proname = 'admin_set_business_status' and prosrc not like '%security_logs%'), 'rollback 284: admin_set_business_status is the 245 version (no log)');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''rejected'')'), 'rollback 284: the old status function works');
select pg_temp.back();
select pg_temp.chk((select verified_by is null and verified_at is null from public.businesses where id = pg_temp.u(500)), 'rollback 284: the old version clears the provenance again');
SQL
cat "$M4" "$M5"
cat <<'SQL'
select pg_temp.chk((select count(*) = 1 from pg_proc where proname = 'owner_business_reports' and pronargs = 2) and (select count(*) = 3 from pg_proc where proname in ('admin_grant_role','admin_revoke_role','admin_log_business_access')), 're-apply 284 + 285 after the rollbacks: everything is back');
select 'MD5|' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.proname in ('owner_business_reports', 'admin_set_business_status', 'admin_grant_role', 'admin_revoke_role', 'admin_log_business_access') order by 1;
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
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
