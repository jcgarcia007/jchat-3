#!/usr/bin/env bash
# Prueba LOCAL de las migraciones 287 (aditiva) y 288 (restrictiva) — seguridad L4-2. TODO dentro de UNA transacción que termina en ROLLBACK (258…286 se aplican dentro).
#   (a) base actual (258…286)      → cuerpos de las funciones que se reescriben (md5) y filas locales que incumplen la regla del recibo
#   (b) 287 aplicada               → cada acción de administración deja EXACTAMENTE una fila en security_logs con el actor correcto; un usuario normal no ejecuta nada
#   (c) 288 aplicada               → authenticated solo lee security_logs; todo lo que escribe sigue funcionando; promo_codes sin DELETE directo; disputes sin anon
#   (d) idempotencia (287 y 288 dos veces), rollback de 288 y de 287 (cuerpos y privilegios idénticos a (a)) y todo otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_287_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M7="$ROOT/supabase/migrations/287_l4_admin_audit_and_cleanup.sql"
M8="$ROOT/supabase/migrations/288_l4_security_logs_promo_disputes_revoke.sql"
R7="$ROOT/supabase/rollbacks/287_l4_admin_audit_and_cleanup_rollback.sql"
R8="$ROOT/supabase/rollbacks/288_l4_security_logs_promo_disputes_revoke_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=286'); do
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
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2870000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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
create function pg_temp.fnmd5() returns table (line text) language sql as $$
  select p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and p.proname in ('create_promo_code', 'record_affiliate_payout', 'admin_review_match_photo', 'review_mode_set', 'review_mode_off', 'review_group_add_member',
                       'review_group_add_business', 'review_group_set_status', 'owner_set_employee_receipt_name', 'admin_unban_email')
$$;
create function pg_temp.acl_snapshot() returns table (line text) language sql as $$
  select c.relname || '|' || case when a.grantee = 0 then 'public' else a.grantee::regrole::text end || '|' || a.privilege_type
    from pg_class c cross join lateral aclexplode(c.relacl) a
   where c.oid in ('public.security_logs'::regclass, 'public.promo_codes'::regclass, 'public.disputes'::regclass)
     and (a.grantee = 0 or a.grantee::regrole::text in ('anon', 'authenticated'))
$$;
create function pg_temp.nlogs(a text, t uuid) returns bigint language sql as $$ select count(*) from public.security_logs where action = a and (t is null or target_id = t) $$;
grant execute on all functions in schema pg_temp to public;
-- The 245 baseline lists REFERENCES/TRIGGER/TRUNCATE for authenticated on security_logs/promo_codes and MAINTAIN for anon on disputes; a local container may lack them.
grant references, trigger, truncate on public.security_logs to authenticated;
grant references, trigger, truncate on public.promo_codes to authenticated;
grant maintain on public.disputes to anon;
create temp table t_md5_a on commit drop as select line from pg_temp.fnmd5();
create temp table t_acl_a on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_a, t_acl_a to public;

-- Users: 1 super_admin · 2 ops_admin · 3 normal · 4 owner of 500 · 5 employee · 6 review candidate · 7 match photo owner · 8/9 employees to insert
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u287' || n || '@example.com' from generate_series(1, 9) n;
insert into public.users (id, username) select pg_temp.u(n), 'u287_' || n from generate_series(1, 9) n on conflict (id) do nothing;
update public.users set username = 'u287_' || right(id::text, 1) where id in (select pg_temp.u(n) from generate_series(1, 9) n);
set local session_replication_role = replica;
insert into public.admin_roles (user_id, role) values (pg_temp.u(1), 'super_admin'), (pg_temp.u(2), 'ops_admin');
insert into public.businesses (id, owner_id, name, slug, status, is_active) values (pg_temp.u(500), pg_temp.u(4), 'Bar 287', 'bar-287', 'active', true);
update public.users set plan = 'pro' where id = pg_temp.u(4);
insert into public.employees (id, business_id, user_id, role, status, receipt_display_name) values (pg_temp.u(800), pg_temp.u(500), pg_temp.u(5), 'staff', 'active', 'Old Name');
insert into public.platform_config (id) values (true) on conflict (id) do nothing;
update public.platform_config set affiliate_payouts_enabled = true, affiliate_clawback_days = 0 where id = true;
insert into public.affiliates (id, affiliate_number, name, commission_pct, created_by, tax_form_on_file) values (pg_temp.u(900), 'A287', 'Aff One', 10, pg_temp.u(1), true);
insert into public.affiliate_commissions (id, affiliate_id, base_amount_cents, commission_pct, commission_amount_cents, user_id, created_at) values
  (pg_temp.u(910), pg_temp.u(900), 10000, 10, 1000, pg_temp.u(3), now() - interval '40 days');
insert into public.match_photos (id, user_id, path) values (pg_temp.u(920), pg_temp.u(7), 'p/920.jpg'), (pg_temp.u(921), pg_temp.u(7), 'p/921.jpg');
insert into public.promo_codes (id, code, plan, trial_days, redeemed_by, redeemed_at, created_by) values
  (pg_temp.u(930), 'REDEEMED0001', 'pro', 30, pg_temp.u(3), now(), pg_temp.u(1)),
  (pg_temp.u(931), 'FREECODE0001', 'business', 14, null, null, pg_temp.u(1));
set local session_replication_role = origin;

-- ═══════════════ (a) base actual (258…286), sin 287/288 ═══════════════
select pg_temp.chk((select count(*) = 0 from public.employees where receipt_display_name is not null
   and (char_length(receipt_display_name) > 40 or receipt_display_name ~ '[[:cntrl:]​-‏ -‮⁦-⁩﻿]' or receipt_display_name <> btrim(receipt_display_name) or btrim(receipt_display_name) = '')), '(a) no local employees row breaks the receipt-name rule (so the trigger can be added)');
select pg_temp.chk((select count(*) = 10 from t_md5_a), '(a) the ten functions that 287 does not need to rewrite blindly exist (baseline bodies recorded)');
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('admin_delete_promo_code', 'receipt_name_normalize', 'affiliates_admin_audit', 'employees_receipt_name_guard')), '(a) none of the new functions exists yet');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.create_promo_code(''pro'', 30, null)'), '(a) today: create_promo_code works and leaves no trace');
select pg_temp.back();
select pg_temp.chk(pg_temp.nlogs('promo_code_created', null) = 0, '(a) today: no promo_code_created row');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.security_logs (actor_id, action) values ({3}, ''forged'')'), 'row-level security', '(a) today: a normal user is stopped by RLS (no policy) when writing security_logs, not by privileges');
select pg_temp.back();
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M7"; printf '\n$wrap$, %s);\n' "'287 applies on the current base'"
cat "$M7"
cat <<'SQL'
create temp table t_md5_b on commit drop as select line from pg_temp.fnmd5();
grant all on t_md5_b to public;
-- ═══════════════ (b) 287 aplicada ═══════════════
-- A1 códigos promocionales
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.create_promo_code(''pro'', 45, ''2027-01-31T10:00:00Z'')'), '(b) promo: the admin creates a code');
select pg_temp.err(pg_temp.q('select public.create_promo_code(''gold'', 30, null)'), 'INVALID_PLAN', '(b) promo: same error for an invalid plan');
select pg_temp.err(pg_temp.q('select public.create_promo_code(''pro'', 0, null)'), 'INVALID_TRIAL_DAYS', '(b) promo: same error for invalid days');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs l join public.promo_codes c on c.id = l.target_id
    where l.action = 'promo_code_created' and l.actor_id = pg_temp.u(1) and l.target_type = 'promo_code' and l.detail = 'code=' || c.code || ' plan=pro days=45 expires=2027-01-31'), '(b) promo: exactly ONE promo_code_created row: actor, code, plan, days, expiry');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.create_promo_code(''pro'', 30, null)'), 'NOT_AUTHORIZED', '(b) promo: a normal user cannot create (same error)');
select pg_temp.err(pg_temp.q('select public.admin_delete_promo_code({931})'), 'forbidden', '(b) promo: a normal user cannot delete through the function');
select pg_temp.back();
select pg_temp.anon();
select pg_temp.err(pg_temp.q('select public.admin_delete_promo_code({931})'), 'permission denied', '(b) promo: anon cannot execute admin_delete_promo_code');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.chk((select public.admin_delete_promo_code(pg_temp.u(930))), '(b) promo: the admin deletes a REDEEMED code (true)');
select pg_temp.chk((select public.admin_delete_promo_code(pg_temp.u(931))), '(b) promo: the admin deletes an unredeemed code (true)');
select pg_temp.chk(not (select public.admin_delete_promo_code(pg_temp.u(931))), '(b) promo: deleting a code that no longer exists answers false');
select pg_temp.back();
select pg_temp.chk((select count(*) = 0 from public.promo_codes where id in (pg_temp.u(930), pg_temp.u(931))), '(b) promo: both rows are gone');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'promo_code_deleted' and target_id = pg_temp.u(930) and actor_id = pg_temp.u(1)
    and detail = 'code=REDEEMED0001 plan=pro redeemed=1 redeemed_by=' || pg_temp.u(3)::text), '(b) promo: the redeemed code is logged ONCE with its code and the redeemer id (the row that kept it is gone)');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'promo_code_deleted' and target_id = pg_temp.u(931) and detail = 'code=FREECODE0001 plan=business redeemed=0'), '(b) promo: the unredeemed code is logged once, redeemed=0');
select pg_temp.chk(pg_temp.nlogs('promo_code_deleted', null) = 2, '(b) promo: no row for the false answer or the refused attempts (2 in total)');
-- A2 afiliados
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('insert into public.affiliates (id, affiliate_number, name, commission_pct, created_by) values ({901}, ''A287B'', ''Aff Two'', 12.5, {1})'), '(b) affiliates: the admin creates an affiliate from the panel (direct insert)');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'affiliate_created' and target_id = pg_temp.u(901) and actor_id = pg_temp.u(1) and detail = 'number=A287B commission_pct=12.50 status=active'), '(b) affiliates: exactly one affiliate_created row (number, pct, status; no name/email)');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('update public.affiliates set name = ''Renamed'', phone = ''555'', notes = ''n'' where id = {901}'), '(b) affiliates: a name/phone/notes edit');
select pg_temp.back();
select pg_temp.chk(pg_temp.nlogs('affiliate_updated', pg_temp.u(901)) = 0, '(b) affiliates: ... leaves no row (not money, not state)');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('update public.affiliates set commission_pct = 15 where id = {901}'), '(b) affiliates: commission change');
select pg_temp.noerr(pg_temp.q('update public.affiliates set payouts_held = true where id = {901}'), '(b) affiliates: hold payouts');
select pg_temp.noerr(pg_temp.q('update public.affiliates set status = ''suspended'', tax_form_on_file = true, tax_form_type = ''w9'' where id = {901}'), '(b) affiliates: state + tax form in ONE statement');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'affiliate_updated' and target_id = pg_temp.u(901) and detail = 'commission_pct 12.50->15.00'), '(b) affiliates: one row for the commission change');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'affiliate_updated' and target_id = pg_temp.u(901) and detail = 'payouts_held false->true'), '(b) affiliates: one row for the hold');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'affiliate_updated' and target_id = pg_temp.u(901) and detail = 'status active->suspended; tax_form_on_file false->true; tax_form_type -->w9' and actor_id = pg_temp.u(1)), '(b) affiliates: ONE row for a multi-field change, with the actor');
update public.affiliates set commission_pct = 99 where id = pg_temp.u(901);
select pg_temp.chk(pg_temp.nlogs('affiliate_updated', pg_temp.u(901)) = 3, '(b) affiliates: a server/superuser update (no session) leaves no row');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.affiliates (affiliate_number, name, commission_pct, created_by) values (''A287C'', ''Evil'', 90, {3})'), 'row-level security', '(b) affiliates: a normal user cannot create one');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.chk((select (public.record_affiliate_payout(pg_temp.u(900), null, 'bank transfer', 'REF-1', 'private note')).amount_cents) = 1000, '(b) payout: the admin records a payout (1000)');
select pg_temp.err(pg_temp.q('select public.record_affiliate_payout({900}, null, ''bank'')'), 'no payable commissions', '(b) payout: same error when nothing is payable');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'affiliate_payout_recorded' and target_id = pg_temp.u(900) and actor_id = pg_temp.u(1)
    and detail like 'payout=% amount_cents=1000 usd commissions=1 method=bank transfer'), '(b) payout: ONE row (payout id, amount, currency, commissions, method; no reference or note)');
select pg_temp.chk((select count(*) = 0 from public.security_logs where detail like '%private note%' or detail like '%REF-1%'), '(b) payout: free text never reaches the log');
select pg_temp.chk(pg_temp.nlogs('affiliate_payout_recorded', null) = 1, '(b) payout: the failed attempt left nothing');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.record_affiliate_payout({900}, null, ''bank'')'), 'not authorized', '(b) payout: a normal user cannot (same error)');
select pg_temp.back();
-- A3 modo de revisión
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.review_mode_set(7)'), '(b) review: enable for 7 days');
select pg_temp.err(pg_temp.q('select public.review_mode_set(31)'), 'invalid_days', '(b) review: same error for 31 days');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'review_mode_enabled' and actor_id = pg_temp.u(1) and detail like 'days=7 until=20%Z'), '(b) review: ONE review_mode_enabled row (days, until)');
select pg_temp.chk((select enabled_until is not null and enabled_by = pg_temp.u(1) from public.review_mode), '(b) review: enabled_until/enabled_by still written as before');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.review_mode_off()'), '(b) review: disable');
select pg_temp.chk((select public.review_group_add_member('u287_6', 'qa')) = pg_temp.u(6), '(b) review: add member (returns the id as before)');
select pg_temp.err(pg_temp.q('select public.review_group_add_member(''nobody_here'', ''qa'')'), 'user_not_found', '(b) review: same error for an unknown user');
select pg_temp.err(pg_temp.q('select public.review_group_add_member(''u287_6'', ''boss'')'), 'invalid_kind', '(b) review: same error for an invalid kind');
select pg_temp.chk((select public.review_group_add_business('bar-287')) = pg_temp.u(500), '(b) review: add business (returns the id as before)');
select pg_temp.err(pg_temp.q('select public.review_group_add_business(''no-such-bar'')'), 'business_not_found', '(b) review: same error for an unknown business');
select pg_temp.noerr(pg_temp.q('select public.review_group_set_status(''member'', ''u287_6'', ''paused'')'), '(b) review: pause a member');
select pg_temp.noerr(pg_temp.q('select public.review_group_set_status(''business'', ''bar-287'', ''retired'')'), '(b) review: retire a business');
select pg_temp.err(pg_temp.q('select public.review_group_set_status(''member'', ''nobody_here'', ''paused'')'), 'not_in_group', '(b) review: same error when not in the group');
select pg_temp.err(pg_temp.q('select public.review_group_set_status(''member'', ''u287_6'', ''gone'')'), 'invalid_status', '(b) review: same error for an invalid status');
select pg_temp.err(pg_temp.q('select public.review_group_set_status(''team'', ''x'', ''paused'')'), 'invalid_target', '(b) review: same error for an invalid target');
select pg_temp.back();
select pg_temp.chk(pg_temp.nlogs('review_mode_disabled', null) = 1, '(b) review: ONE review_mode_disabled row');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'review_group_member_added' and target_id = pg_temp.u(6) and target_type = 'user' and detail = 'kind=qa' and actor_id = pg_temp.u(1)), '(b) review: ONE member-added row (target user, kind)');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'review_group_business_added' and target_id = pg_temp.u(500) and target_type = 'business' and actor_id = pg_temp.u(1)), '(b) review: ONE business-added row');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'review_group_status_changed' and target_id = pg_temp.u(6) and target_type = 'user' and detail = 'status=paused'), '(b) review: ONE status row for the member');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'review_group_status_changed' and target_id = pg_temp.u(500) and target_type = 'business' and detail = 'status=retired'), '(b) review: ONE status row for the business');
select pg_temp.chk((select status = 'paused' from public.review_group_members where user_id = pg_temp.u(6)) and (select status = 'retired' from public.review_group_businesses where business_id = pg_temp.u(500)), '(b) review: the group tables changed exactly as before');
select pg_temp.chk((select count(*) = 6 from public.security_logs where action like 'review\_%' escape '\'), '(b) review: 6 rows in total (enable, disable, member, business, 2 statuses): refused attempts left nothing');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.review_mode_set(7)'), 'forbidden', '(b) review: a normal user cannot enable');
select pg_temp.err(pg_temp.q('select public.review_mode_off()'), 'forbidden', '(b) review: ... nor disable');
select pg_temp.err(pg_temp.q('select public.review_group_add_member(''u287_7'', ''qa'')'), 'forbidden', '(b) review: ... nor add a member');
select pg_temp.err(pg_temp.q('select public.review_group_add_business(''bar-287'')'), 'forbidden', '(b) review: ... nor a business');
select pg_temp.err(pg_temp.q('select public.review_group_set_status(''member'', ''u287_6'', ''active'')'), 'forbidden', '(b) review: ... nor change a status');
select pg_temp.back();
-- A4 fotos de Match
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.admin_review_match_photo({920}, true)'), '(b) match: approve');
select pg_temp.noerr(pg_temp.q('select public.admin_review_match_photo({921}, false, repeat(''x'', 300))'), '(b) match: reject with a 300-character reason');
select pg_temp.noerr(pg_temp.q('select public.admin_review_match_photo({999}, true)'), '(b) match: a photo that does not exist is a silent no-op as before');
select pg_temp.back();
select pg_temp.chk((select status = 'approved' and needs_review = false from public.match_photos where id = pg_temp.u(920)) and (select status = 'rejected' and length(rejection_reason) = 200 from public.match_photos where id = pg_temp.u(921)), '(b) match: the photo rows change exactly as before');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'match_photo_approved' and target_id = pg_temp.u(920) and target_type = 'match_photo' and actor_id = pg_temp.u(1) and detail is null), '(b) match: ONE approved row');
select pg_temp.chk((select count(*) = 1 from public.security_logs where action = 'match_photo_rejected' and target_id = pg_temp.u(921) and actor_id = pg_temp.u(1) and length(detail) = 200), '(b) match: ONE rejected row, reason cut to 200');
select pg_temp.chk((select count(*) = 2 from public.security_logs where action like 'match\_photo\_%' escape '\'), '(b) match: nothing for the unknown photo');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.admin_review_match_photo({920}, false)'), 'not_admin', '(b) match: a normal user cannot (same error)');
select pg_temp.back();
select pg_temp.chk((select count(*) = 2 from public.security_logs where action like 'match\_photo\_%' escape '\'), '(b) match: the refused attempt left nothing');
-- A5 admin_unban_email
select pg_temp.chk((select line from t_md5_a where line like 'admin_unban_email%') = (select line from t_md5_b where line like 'admin_unban_email%'), '(b) unban: admin_unban_email is NOT rewritten (it already logs email_unbanned since 267)');
-- la fila de registro es legible para el panel y para nadie más
select pg_temp.login(1);
select pg_temp.chk((select count(*) > 10 from public.security_logs), '(b) panel: a platform admin reads security_logs');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.chk((select count(*) = 0 from public.security_logs), '(b) panel: a normal user reads nothing');
select pg_temp.err(pg_temp.q('insert into public.security_logs (actor_id, action) values ({3}, ''forged'')'), 'row-level security', '(b) log: a normal user still cannot write (RLS)');
select pg_temp.zero(pg_temp.q('delete from public.security_logs'), '(b) log: ... nor delete');
select pg_temp.back();
-- B2 regla del recibo
select pg_temp.login(4);
select pg_temp.noerr(pg_temp.q('insert into public.employees (business_id, user_id, role, status, receipt_display_name) values ({500}, {8}, ''staff'', ''pending'', ''  Ana B.  '')'), '(b) receipt: the owner adds an employee with a name');
select pg_temp.err(pg_temp.q('insert into public.employees (business_id, user_id, role, status, receipt_display_name) values ({500}, {9}, ''staff'', ''pending'', repeat(''a'', 41))'), 'receipt_name_too_long', '(b) receipt: the add refuses 41 characters (now validated in the server)');
select pg_temp.err(pg_temp.q('insert into public.employees (business_id, user_id, role, status, receipt_display_name) values ({500}, {9}, ''staff'', ''pending'', E''A\nB'')'), 'receipt_name_invalid_chars', '(b) receipt: the add refuses a newline');
select pg_temp.err(pg_temp.q('insert into public.employees (business_id, user_id, role, status, receipt_display_name) values ({500}, {9}, ''staff'', ''pending'', E''A‮B'')'), 'receipt_name_invalid_chars', '(b) receipt: the add refuses a bidi override');
select pg_temp.noerr(pg_temp.q('insert into public.employees (business_id, user_id, role, status, receipt_display_name) values ({500}, {9}, ''staff'', ''pending'', repeat(''é'', 40))'), '(b) receipt: 40 accented characters are fine (characters, not bytes)');
select pg_temp.back();
select pg_temp.chk((select receipt_display_name = 'Ana B.' from public.employees where user_id = pg_temp.u(8)), '(b) receipt: the stored name is trimmed');
select pg_temp.chk((select count(*) = 0 from public.employees where user_id = pg_temp.u(9) and receipt_display_name is distinct from repeat('é', 40)), '(b) receipt: refused inserts left no row');
select pg_temp.login(4);
select pg_temp.noerr(pg_temp.q('insert into public.employees (business_id, user_id, role, status) values ({500}, {6}, ''staff'', ''pending'')'), '(b) receipt: an add WITHOUT a name still works (NULL)');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), '  Maria G.  ')) = 'Maria G.', '(b) receipt: the owner function still trims and returns');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, repeat(''a'', 41))'), 'receipt_name_too_long', '(b) receipt: the function keeps its error (too long)');
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, E''Ma\tria'')'), 'receipt_name_invalid_chars', '(b) receipt: the function keeps its error (control)');
select pg_temp.chk((select public.owner_set_employee_receipt_name(pg_temp.u(800), '   ')) is null, '(b) receipt: blank clears the name');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('select public.owner_set_employee_receipt_name({800}, ''x'')'), 'forbidden', '(b) receipt: the function keeps its authorization (forbidden)');
select pg_temp.back();
select pg_temp.err(pg_temp.q('update public.employees set receipt_display_name = repeat(''z'', 50) where id = {800}'), 'receipt_name_too_long', '(b) receipt: even a server/superuser UPDATE of the column is validated');
select pg_temp.chk((select count(*) = 1 from pg_proc where pronamespace = 'public'::regnamespace and position('u200b' in prosrc) > 0 and position('receipt_name' in prosrc) > 0), '(b) receipt: the rule (the regex) lives in ONE function only');
select pg_temp.chk((select proname = 'receipt_name_normalize' from pg_proc where pronamespace = 'public'::regnamespace and position('u200b' in prosrc) > 0 and position('receipt_name' in prosrc) > 0), '(b) receipt: ... and it is receipt_name_normalize');
select pg_temp.chk(not has_function_privilege('anon', 'public.receipt_name_normalize(text)', 'execute') and not has_function_privilege('authenticated', 'public.employees_receipt_name_guard()', 'execute') and not has_function_privilege('authenticated', 'public.affiliates_admin_audit()', 'execute') and not has_function_privilege('anon', 'public.admin_delete_promo_code(uuid)', 'execute') and has_function_privilege('authenticated', 'public.admin_delete_promo_code(uuid)', 'execute'), '(b) functions: execute grants as intended');
select pg_temp.chk((select count(*) = 10 from t_md5_b t join t_md5_a a using (line)) = false, '(b) the rewritten functions really changed (md5 differs from (a))');
create temp table t_md5_after on commit drop as select line from pg_temp.fnmd5();
create temp table t_acl_b on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_after, t_acl_b to public;
select pg_temp.chk((select count(*) from t_md5_a t join t_md5_b b using (line)) = 1, '(b) only admin_unban_email kept its body (9 of 10 changed)');

-- ═══════════════ (c) 288 aplicada ═══════════════
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M8"; printf '\n$wrap$, %s);\n' "'288 applies on top of 287'"
cat "$M8"
cat <<'SQL'
select pg_temp.chk(has_table_privilege('authenticated', 'public.security_logs', 'select')
  and not has_table_privilege('authenticated', 'public.security_logs', 'insert') and not has_table_privilege('authenticated', 'public.security_logs', 'delete')
  and not has_table_privilege('authenticated', 'public.security_logs', 'update') and not has_table_privilege('authenticated', 'public.security_logs', 'truncate')
  and not has_table_privilege('authenticated', 'public.security_logs', 'references') and not has_table_privilege('authenticated', 'public.security_logs', 'trigger')
  and not has_table_privilege('authenticated', 'public.security_logs', 'maintain'), '(c) log: authenticated keeps ONLY select on security_logs');
select pg_temp.chk(not has_table_privilege('anon', 'public.security_logs', 'select'), '(c) log: anon still has nothing (286)');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.security_logs (actor_id, action) values ({3}, ''forged'')'), 'permission denied', '(c) log: a normal user''s insert is now refused by privileges');
select pg_temp.err('delete from public.security_logs', 'permission denied', '(c) log: ... and the delete');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('insert into public.security_logs (actor_id, action) values ({1}, ''forged'')'), 'permission denied', '(c) log: not even an admin writes from the browser');
select pg_temp.chk((select count(*) > 10 from public.security_logs), '(c) panel: the admin still READS the log (super-admin alerts / dashboard)');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.chk((select count(*) = 0 from public.security_logs), '(c) panel: the owner reads nothing');
select pg_temp.back();
-- todo lo que escribe sigue funcionando (SECURITY DEFINER / service_role)
create temp table t_n0 on commit drop as select count(*) as n from public.security_logs;
grant all on t_n0 to public;
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.create_promo_code(''business'', 10, null)'), '(c) writers: create_promo_code still logs after the revoke');
select pg_temp.noerr(pg_temp.q('select public.review_mode_off()'), '(c) writers: review_mode_off still logs');
select pg_temp.noerr(pg_temp.q('select public.admin_review_match_photo({920}, false, ''late'')'), '(c) writers: admin_review_match_photo still logs');
select pg_temp.noerr(pg_temp.q('update public.affiliates set payouts_held = false where id = {901}'), '(c) writers: the affiliates trigger still logs');
select pg_temp.noerr(pg_temp.q('select public.admin_set_business_status({500}, ''verified'')'), '(c) writers: admin_set_business_status (284) still logs');
select pg_temp.noerr(pg_temp.q('select public.admin_grant_role({6}, ''ops_admin'')'), '(c) writers: admin_grant_role (284) still logs');
select pg_temp.noerr(pg_temp.q('select public.admin_log_business_access({500}, ''why'')'), '(c) writers: admin_log_business_access (284) still logs');
select pg_temp.back();
select pg_temp.chk((select count(*) - (select n from t_n0) = 7 from public.security_logs), '(c) writers: seven actions, seven new rows (each exactly one)');
select pg_temp.svc();
select pg_temp.noerr(pg_temp.q('insert into public.security_logs (actor_id, action, target_type, detail) values (null, ''delete_account_test'', ''user'', ''ok'')'), '(c) writers: service_role (Edge Functions) still inserts');
select pg_temp.back();
-- promo_codes
select pg_temp.login(1);
select pg_temp.err(pg_temp.q('delete from public.promo_codes where id = (select id from public.promo_codes limit 1)'), 'permission denied', '(c) promo: the direct delete is refused');
select pg_temp.noerr(pg_temp.q('update public.promo_codes set active = false where id = (select id from public.promo_codes limit 1)'), '(c) promo: activate/deactivate (UPDATE active) still works');
select pg_temp.chk((select count(*) >= 1 from public.promo_codes), '(c) promo: the admin still reads the list');
select pg_temp.chk((select public.admin_delete_promo_code((select id from public.promo_codes order by created_at limit 1))), '(c) promo: the function deletes');
select pg_temp.back();
-- disputes
select pg_temp.chk(not has_table_privilege('anon', 'public.disputes', 'select') and not has_table_privilege('anon', 'public.disputes', 'maintain'), '(c) disputes: anon has nothing');
select pg_temp.chk(has_table_privilege('authenticated', 'public.disputes', 'select') and has_table_privilege('authenticated', 'public.disputes', 'insert'), '(c) disputes: authenticated untouched (read + insert under RLS)');
create temp table t_acl_c on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_acl_c to public;

-- ═══════════════ (d) idempotencia, rollbacks ═══════════════
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M7"; printf '\n$wrap$, %s);\n' "'287 a second time (idempotent)'"
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M8"; printf '\n$wrap$, %s);\n' "'288 a second time (idempotent)'"
printf 'select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = %s and tgname = %s), %s);\n' "'public.affiliates'::regclass" "'trg_affiliates_admin_audit'" "'(d) the affiliates trigger exists once'"
printf 'select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = %s and tgname = %s), %s);\n' "'public.employees'::regclass" "'trg_employees_receipt_name_guard'" "'(d) the employees trigger exists once'"
printf 'select pg_temp.chk(not exists (select 1 from (select line from t_md5_after except select line from pg_temp.fnmd5()) x) and not exists (select 1 from (select line from pg_temp.fnmd5() except select line from t_md5_after) y), %s);\n' "'(d) running 287 again changes no function body'"
cat "$R8"
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from (select line from t_acl_b except select line from pg_temp.acl_snapshot()) x) and not exists (select 1 from (select line from pg_temp.acl_snapshot() except select line from t_acl_b) y), '(d) rollback 288: privileges are EXACTLY those of the state with only 287');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.security_logs (actor_id, action) values ({3}, ''forged'')'), 'row-level security', '(d) rollback 288: back to being stopped by RLS');
select pg_temp.back();
SQL
cat "$R7"
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from (select line from t_md5_a except select line from pg_temp.fnmd5()) x) and not exists (select 1 from (select line from pg_temp.fnmd5() except select line from t_md5_a) y), '(d) rollback 287: all ten function bodies are IDENTICAL (md5) to the base before 287');
create temp table t_md5_rolled on commit drop as select line from pg_temp.fnmd5();
grant all on t_md5_rolled to public;
select pg_temp.chk((select count(*) = 0 from pg_proc where proname in ('admin_delete_promo_code', 'receipt_name_normalize', 'affiliates_admin_audit', 'employees_receipt_name_guard')), '(d) rollback 287: the four new functions are gone');
select pg_temp.chk((select count(*) = 0 from pg_trigger where tgname in ('trg_affiliates_admin_audit', 'trg_employees_receipt_name_guard')), '(d) rollback 287: both triggers are gone');
select pg_temp.chk(not exists (select 1 from (select line from t_acl_a except select line from pg_temp.acl_snapshot()) x) and not exists (select 1 from (select line from pg_temp.acl_snapshot() except select line from t_acl_a) y), '(d) rollback 287+288: privileges are EXACTLY those of the base (a)');
create temp table t_n1 on commit drop as select count(*) as n from public.security_logs;
grant all on t_n1 to public;
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('select public.create_promo_code(''pro'', 5, null)'), '(d) rollback: the old create_promo_code works');
select pg_temp.back();
select pg_temp.chk((select count(*) = (select n from t_n1) from public.security_logs), '(d) rollback: ... and leaves no trace again (state (a))');
SQL
cat "$M7"
cat "$M8"
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from (select line from t_md5_after except select line from pg_temp.fnmd5()) x) and not exists (select 1 from (select line from pg_temp.fnmd5() except select line from t_md5_after) y), '(d) re-apply 287: the bodies are the same as the first time');
select pg_temp.chk(not exists (select 1 from (select line from t_acl_c except select line from pg_temp.acl_snapshot()) x) and not exists (select 1 from (select line from pg_temp.acl_snapshot() except select line from t_acl_c) y), '(d) re-apply 288: privileges are the same as the first time');
select pg_temp.login(1);
select pg_temp.chk((select public.admin_delete_promo_code((select id from public.promo_codes order by created_at limit 1))), '(d) re-apply: the delete function works again');
select pg_temp.back();
select 'MD5BEFORE|' || line from t_md5_a order by 1;
select 'MD5AFTER|' || line from t_md5_after order by 1;
select 'MD5ROLLED|' || line from t_md5_rolled order by 1;
select 'MD5NEW|' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.proname in ('admin_delete_promo_code', 'receipt_name_normalize', 'affiliates_admin_audit', 'employees_receipt_name_guard') order by 1;
select 'ACL_A|' || line from t_acl_a order by 1;
select 'ACL_B|' || line from t_acl_b order by 1;
select 'ACL_C|' || line from t_acl_c order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR:|FATAL|psql:" | head -40
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
if [ -n "${SHOW_MD5:-}" ]; then echo "$OUT" | grep -E '^(MD5|ACL)' | sed -e 's/^/  /'; fi
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
