#!/usr/bin/env bash
# Prueba LOCAL de la migración 289 (seguridad L4-3). TODO dentro de UNA transacción que termina en ROLLBACK (258…288 se aplican dentro).
#   (a) base actual (258…288) → md5 de las funciones que se reescriben, y cada problema REPRODUCIDO antes del arreglo (N1 subdomain, N3 public_locations,
#                               N4 lista de presentes por sala, N8 última fila super_admin)
#   (b) 289 aplicada          → cada punto: N1 (permiso, guard, regla cruzada, resolver igual que antes), N3, N4, N8, N9a, N9b
#   (c) idempotencia (289 dos veces), rollback (cuerpos, privilegios y política idénticos a (a)) y 289 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_289_local.sh     (SHOW_MD5=1 muestra los md5 y los privilegios)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M9="$ROOT/supabase/migrations/289_l4_subdomain_locations_presence_admin_guard.sql"
R9="$ROOT/supabase/rollbacks/289_l4_subdomain_locations_presence_admin_guard_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=288'); do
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
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2890000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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
     and p.proname in ('businesses_client_insert_guard', 'validate_business_subdomain', 'validate_business_slug', 'resolve_venue_entry', 'room_present_users',
                       'record_affiliate_payout', 'affiliates_admin_audit', 'admin_revoke_role', 'admin_roles_guard_delete')
$$;
create function pg_temp.acl_snapshot() returns table (line text) language sql as $$
  select p.oid::regprocedure::text || '|' || case when a.grantee = 0 then 'public' else a.grantee::regrole::text end || '|' || a.privilege_type
    from pg_proc p cross join lateral aclexplode(p.proacl) a
   where p.pronamespace = 'public'::regnamespace
     and p.proname in ('businesses_client_insert_guard', 'validate_business_subdomain', 'validate_business_slug', 'resolve_venue_entry', 'room_present_users',
                       'record_affiliate_payout', 'affiliates_admin_audit', 'admin_revoke_role', 'admin_roles_guard_delete')
  union all
  select 'businesses insert|' || a.attname || '|' || r.rolname
    from pg_attribute a cross join pg_roles r
   where a.attrelid = 'public.businesses'::regclass and a.attnum > 0 and not a.attisdropped and r.rolname in ('anon', 'authenticated')
     and has_column_privilege(r.rolname, 'public.businesses', a.attname, 'insert')
  union all
  select 'public_locations policy|' || polname || '|' || coalesce(pg_get_expr(polqual, polrelid), '') || '|' || coalesce(pg_get_expr(polwithcheck, polrelid), '')
    from pg_policy where polrelid = 'public.public_locations'::regclass
$$;
create function pg_temp.nlogs(a text, t uuid) returns bigint language sql as $$ select count(*) from public.security_logs where action = a and (t is null or target_id = t) $$;
create function pg_temp.ids(room uuid) returns uuid[] language sql as $$ select coalesce(array_agg(id order by id), '{}') from public.room_present_users(room) $$;
create function pg_temp.reslist() returns table (label text, business_id uuid, room_id uuid, table_label text) language sql as $$
  select v.l, r.business_id, r.room_id, r.table_label
    from (select slug as l from public.businesses where slug like 'v289-%' or slug in ('main-bar', 'other-bar')
          union all select subdomain from public.businesses where subdomain like 'sd289-%' or subdomain = 'sub501') v
    cross join lateral public.resolve_venue_entry(v.l) r
$$;
grant execute on all functions in schema pg_temp to public;
create temp table t_md5_a on commit drop as select line from pg_temp.fnmd5();
create temp table t_def_a on commit drop as select pg_get_functiondef('public.resolve_venue_entry(text,text,text,text)'::regprocedure) as d;
create temp table t_acl_a on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_a, t_acl_a to public;

-- Usuarios: 1 admin (ops_admin) · 2 ops_admin (se borra) · 3 normal (intenta el alta) · 4 dueño de 500 · 5 dueño de 501 · 6..9 presentes · 10 vetado de R2 · 11 vetado del local
--           12 suspendido · 13 incógnito · 14 bloqueado por 6 · 15 presencia vencida · 16 presente en otro local · 17 super_admin (se añade) · 19 normal (se borra)
--           20 sin presencia · 21 único super_admin
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u289' || n || '@example.com' from generate_series(1, 30) n;
insert into public.users (id, username) select pg_temp.u(n), 'u289_' || n from generate_series(1, 30) n on conflict (id) do nothing;
update public.users set username = 'u289_' || n from generate_series(1, 30) n where id = pg_temp.u(n);
set local session_replication_role = replica;
insert into public.admin_roles (user_id, role) values (pg_temp.u(1), 'ops_admin'), (pg_temp.u(2), 'ops_admin'), (pg_temp.u(21), 'super_admin');
update public.users set suspended_until = now() + interval '1 day' where id = pg_temp.u(12);
update public.users set is_incognito = true where id = pg_temp.u(13);
insert into public.businesses (id, owner_id, name, slug, status, is_active, subdomain) values
  (pg_temp.u(500), pg_temp.u(4), 'Main 289', 'main-bar', 'active', true, null),
  (pg_temp.u(501), pg_temp.u(5), 'Other 289', 'other-bar', 'active', true, 'sub501');
insert into public.rooms (id, business_id, name, is_main, is_password_protected) values
  (pg_temp.u(600), pg_temp.u(500), 'main', true, false), (pg_temp.u(601), pg_temp.u(500), 'terraza', false, false), (pg_temp.u(603), pg_temp.u(501), 'other', true, false);
insert into public.rooms (id, business_id, name, parent_room_id, is_password_protected) values (pg_temp.u(602), pg_temp.u(500), 'sub', pg_temp.u(601), false);
-- 10 locales para el resolver: 5 solo con slug, 5 con subdomain además
insert into public.businesses (id, owner_id, name, slug, status, is_active, subdomain)
  select pg_temp.u(510 + n), pg_temp.u(4), 'V289 ' || n, 'v289-' || n, 'active', true, case when n % 2 = 0 then 'sd289-' || n end from generate_series(1, 10) n;
insert into public.rooms (id, business_id, name, is_main, is_password_protected) select pg_temp.u(530 + n), pg_temp.u(510 + n), 'main', true, false from generate_series(1, 10) n;
insert into public.room_geo_presence (room_id, user_id, expires_at, last_seen_at) values
  (pg_temp.u(600), pg_temp.u(6), now() + interval '10 minutes', now() - interval '1 minute'),
  (pg_temp.u(601), pg_temp.u(7), now() + interval '10 minutes', now() - interval '2 minutes'),
  (pg_temp.u(602), pg_temp.u(8), now() + interval '10 minutes', now() - interval '3 minutes'),
  (pg_temp.u(600), pg_temp.u(9), now() + interval '10 minutes', now() - interval '4 minutes'), (pg_temp.u(601), pg_temp.u(9), now() + interval '10 minutes', now() - interval '5 minutes'),
  (pg_temp.u(600), pg_temp.u(10), now() + interval '10 minutes', now()), (pg_temp.u(601), pg_temp.u(11), now() + interval '10 minutes', now()),
  (pg_temp.u(600), pg_temp.u(12), now() + interval '10 minutes', now()), (pg_temp.u(601), pg_temp.u(13), now() + interval '10 minutes', now()),
  (pg_temp.u(600), pg_temp.u(14), now() + interval '10 minutes', now()), (pg_temp.u(600), pg_temp.u(15), now() - interval '1 minute', now() - interval '12 minutes'),
  (pg_temp.u(603), pg_temp.u(16), now() + interval '10 minutes', now());
insert into public.bans (room_id, user_id) values (pg_temp.u(601), pg_temp.u(10));
insert into public.bans (business_id, user_id) values (pg_temp.u(500), pg_temp.u(11));
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.u(6), pg_temp.u(14));
insert into public.platform_config (id) values (true) on conflict (id) do nothing;
update public.platform_config set affiliate_payouts_enabled = true, affiliate_clawback_days = 0 where id = true;
insert into public.affiliates (id, affiliate_number, name, commission_pct, created_by, tax_form_on_file) values (pg_temp.u(900), 'A289', 'Aff One', 10, pg_temp.u(1), true);
insert into public.affiliate_commissions (id, affiliate_id, base_amount_cents, commission_pct, commission_amount_cents, user_id, created_at) values
  (pg_temp.u(910), pg_temp.u(900), 10000, 10, 1000, pg_temp.u(3), now() - interval '40 days'),
  (pg_temp.u(911), pg_temp.u(900), 5000, 10, 500, pg_temp.u(3), now() - interval '40 days'),
  (pg_temp.u(912), pg_temp.u(900), 7000, 10, 700, pg_temp.u(3), now() - interval '40 days');
set local session_replication_role = origin;
update public.users set plan = 'pro' where id in (pg_temp.u(3), pg_temp.u(24), pg_temp.u(25));
create temp table t_res_a on commit drop as select * from pg_temp.reslist();
grant all on t_res_a to public;

-- ═══════════════ (a) base actual (258…288), sin 289: los problemas, reproducidos ═══════════════
select pg_temp.chk((select count(*) = 9 from t_md5_a) = false and (select count(*) = 8 from t_md5_a), '(a) the eight functions that 289 rewrites exist, the new guard does not');
select pg_temp.chk((select count(*) = 15 + 3 from t_res_a), '(a) resolver: 10 slugs + 5 subdomains + the three named labels all resolve (' || (select count(*) from t_res_a) || ')');
-- N1
select pg_temp.chk(has_column_privilege('authenticated', 'public.businesses', 'subdomain', 'insert'), '(a) N1: today authenticated CAN insert businesses.subdomain');
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q('insert into public.businesses (owner_id, name, slug, subdomain) values ({3}, ''Squatter'', ''squatter-289'', ''main-bar'')'), '(a) N1 reproduced: an ordinary account creates a business whose subdomain is the slug of another venue');
select pg_temp.back();
select pg_temp.chk((select subdomain = 'main-bar' from public.businesses where slug = 'squatter-289'), '(a) N1: and it keeps the subdomain');
delete from public.businesses where slug = 'squatter-289';
-- N3
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q('insert into public.public_locations (name, lat, lng, created_by) values (''Rogue'', 1, 1, {3})'), '(a) N3 reproduced: an ordinary account writes public_locations');
select pg_temp.back();
delete from public.public_locations where name = 'Rogue';
-- N4
select pg_temp.login(6);
select pg_temp.chk(pg_temp.ids(pg_temp.u(600)) = array[pg_temp.u(6), pg_temp.u(9), pg_temp.u(10)] and pg_temp.u(7) <> all (pg_temp.ids(pg_temp.u(600))),
  '(a) N4 CONFIRMED: someone in the main room does not see who entered by the other root room or the sub-room (' || (select count(*) from public.room_present_users(pg_temp.u(600))) || ' listed)');
select pg_temp.back();
select pg_temp.login(7);
select pg_temp.chk(pg_temp.u(6) <> all (pg_temp.ids(pg_temp.u(601))), '(a) N4 CONFIRMED the other way: from the other root room the people of the main room are missing');
select pg_temp.back();
-- N8
select pg_temp.noerr('delete from public.admin_roles where role = ''super_admin''', '(a) N8 reproduced: the only super_admin row can be deleted directly');
insert into public.admin_roles (user_id, role) values (pg_temp.u(21), 'super_admin');
select pg_temp.chk((select count(*) = 0 from public.security_logs where action = 'admin_role_deleted_outside_function'), '(a) N8: and nothing was logged');
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M9"; printf '\n$wrap$, %s);\n' "'289 applies on the current base'"
cat "$M9"
cat <<'SQL'
create temp table t_md5_b on commit drop as select line from pg_temp.fnmd5();
create temp table t_acl_b on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_b, t_acl_b to public;
-- ═══════════════ (b) 289 aplicada ═══════════════
-- N1 · permisos
select pg_temp.chk(not has_column_privilege('authenticated', 'public.businesses', 'subdomain', 'insert'), '(b) N1: authenticated cannot insert businesses.subdomain');
select pg_temp.chk(not has_table_privilege('authenticated', 'public.businesses', 'insert'), '(b) N1: and the table-level INSERT is gone');
select pg_temp.chk((select count(*) = 0 from pg_attribute a where a.attrelid = 'public.businesses'::regclass and a.attnum > 0 and not a.attisdropped and a.attgenerated = '' and a.attname <> 'subdomain'
                       and not has_column_privilege('authenticated', 'public.businesses', a.attname, 'insert')), '(b) N1: every other column keeps INSERT for authenticated');
select pg_temp.chk(not has_column_privilege('anon', 'public.businesses', 'name', 'insert'), '(b) N1: anon still cannot insert');
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.businesses (owner_id, name, slug, subdomain) values ({3}, ''Squatter'', ''squatter-289'', ''main-bar'')'), 'permission denied', '(b) N1: the squat attempt is refused by privilege');
select pg_temp.noerr(pg_temp.q($q$insert into public.businesses (owner_id, name, slug, category, description, cover_url, icon_emoji, address, lat, lng, radius_m, phone, website, hours, status, plan, is_temporary, event_starts_at, event_ends_at)
  values ({3}, 'Honest 289', 'honest-289', 'bar', 'd', null, '🏢', 'Calle 1', 1, 1, 100, '555', null, '{}'::jsonb, 'pending_verification', 'free', false, null, null)$q$), '(b) N1: the real signup (columns of web/app/business/register) still works');
select pg_temp.back();
select pg_temp.chk((select subdomain is null and is_verified = false from public.businesses where slug = 'honest-289'), '(b) N1: the new business has no subdomain');
-- N1 · guard (aunque el permiso volviera)
grant insert (subdomain) on public.businesses to authenticated;
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.q('insert into public.businesses (owner_id, name, slug, subdomain) values ({3}, ''Guarded'', ''guarded-289'', ''guarded-sd'')'), '(b) N1 guard: with the permission back the alta still works');
select pg_temp.back();
select pg_temp.chk((select subdomain is null from public.businesses where slug = 'guarded-289'), '(b) N1 guard: the subdomain of a non-admin is nulled');
revoke insert (subdomain) on public.businesses from authenticated;
select pg_temp.chk(not has_column_privilege('authenticated', 'public.businesses', 'subdomain', 'insert'), '(b) N1: permission removed again for the rest of the test');
-- N1 · regla cruzada (rol de servicio/administración: el único camino que escribe subdomain)
select pg_temp.svc();
select pg_temp.err('insert into public.businesses (owner_id, name, slug, subdomain) values (' || quote_literal(pg_temp.u(24)) || ', ''X'', ''x-289'', ''main-bar'')', 'subdomain_taken', '(b) N1: a subdomain equal to the slug of ANOTHER business is refused (insert)');
select pg_temp.noerr('insert into public.businesses (owner_id, name, slug, subdomain) values (' || quote_literal(pg_temp.u(24)) || ', ''Y'', ''y-289'', ''free-sd-289'')', '(b) N1: a free subdomain is accepted');
select pg_temp.err('update public.businesses set subdomain = ''other-bar'' where slug = ''y-289''', 'subdomain_taken', '(b) N1: changing a subdomain to another venue slug is refused (update)');
select pg_temp.noerr('update public.businesses set subdomain = ''free-sd-289b'' where slug = ''y-289''', '(b) N1: changing it to a free one works');
select pg_temp.noerr('update public.businesses set name = ''Y2'' where slug = ''y-289''', '(b) N1: another column of the same row does not fire the rule');
select pg_temp.noerr('update public.businesses set subdomain = ''y-289'' where slug = ''y-289''', '(b) N1: a subdomain equal to the slug of the SAME business is fine');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.err('update public.businesses set slug = ''sub501'' where id = ' || quote_literal(pg_temp.u(500)), 'slug_taken', '(b) N1: the owner cannot take another venue''s subdomain as slug');
select pg_temp.noerr('update public.businesses set slug = ''main-bar'' where id = ' || quote_literal(pg_temp.u(500)), '(b) N1: keeping its own slug passes');
select pg_temp.noerr('update public.businesses set slug = ''main-bar-2'' where id = ' || quote_literal(pg_temp.u(500)), '(b) N1: a free slug passes');
select pg_temp.noerr('update public.businesses set slug = ''main-bar'' where id = ' || quote_literal(pg_temp.u(500)), '(b) N1: and back');
select pg_temp.err('update public.businesses set slug = ''www'' where id = ' || quote_literal(pg_temp.u(500)), 'slug_reserved', '(b) N1: reserved names are still refused (283 kept)');
select pg_temp.back();
select pg_temp.err('insert into public.businesses (owner_id, name, slug) values (' || quote_literal(pg_temp.u(25)) || ', ''Z'', ''sub501'')', 'slug_taken', '(b) N1: a new slug equal to another venue subdomain is refused (insert)');
-- N1 · resolver igual que antes
select pg_temp.chk((select count(*) = 18 from pg_temp.reslist()) and not exists (select * from t_res_a except select * from pg_temp.reslist()) and not exists (select * from pg_temp.reslist() except select * from t_res_a),
  '(b) N1: resolve_venue_entry returns the same venue for the 10 slugs, the 5 subdomains and the 3 named labels as before');
select pg_temp.anon();
select pg_temp.chk((select business_slug = 'other-bar' from public.resolve_venue_entry('sub501')), '(b) N1: anon still resolves a venue by subdomain');
select pg_temp.back();
-- el desempate: un subdomain gana al slug del mismo texto (caso histórico)
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, status, is_active, subdomain) values (pg_temp.u(540), pg_temp.u(4), 'Tie A', 'tie-289', 'active', true, null), (pg_temp.u(541), pg_temp.u(4), 'Tie B', 'tie-289-b', 'active', true, 'tie-289');
insert into public.rooms (id, business_id, name, is_main, is_password_protected) values (pg_temp.u(542), pg_temp.u(540), 'm', true, false), (pg_temp.u(543), pg_temp.u(541), 'm', true, false);
set local session_replication_role = origin;
select pg_temp.chk((select count(*) = 1 and bool_and(business_id = pg_temp.u(541)) from public.resolve_venue_entry('tie-289')), '(b) N1: legacy tie — the subdomain match wins, always the same row');
select pg_temp.chk((select position('business_visible_to' in pg_get_functiondef(oid)) > 0 from pg_proc where proname = 'resolve_venue_entry'), '(b) N1: resolve_venue_entry keeps the review-group filter of 262 (business_visible_to)');
select pg_temp.chk((select count(*) = 4 from pg_proc where proname = 'resolve_venue_entry' and prosecdef and has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute') and not has_function_privilege('public', oid, 'execute')) = false
                   and (select count(*) = 1 from pg_proc where proname = 'resolve_venue_entry' and prosecdef and has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute')), '(b) N1: resolve_venue_entry keeps its signature and permissions (definer, anon + authenticated)');

-- N3 · public_locations
select pg_temp.login(3);
select pg_temp.err(pg_temp.q('insert into public.public_locations (name, lat, lng, created_by) values (''Rogue'', 1, 1, {3})'), 'row-level security', '(b) N3: an ordinary account can no longer insert');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('insert into public.public_locations (id, name, lat, lng, created_by) values (' || quote_literal(pg_temp.u(700)) || ', ''Park 289'', 1, 1, {1})'), '(b) N3: a platform admin inserts');
select pg_temp.noerr('update public.public_locations set name = ''Park 289b'' where id = ' || quote_literal(pg_temp.u(700)), '(b) N3: a platform admin edits');
select pg_temp.back();
select pg_temp.login(3);
select pg_temp.chk((select count(*) = 1 from public.public_locations), '(b) N3: any signed-in account still READS');
select pg_temp.zero('update public.public_locations set name = ''Hacked'' where id = ' || quote_literal(pg_temp.u(700)), '(b) N3: an ordinary account edits 0 rows');
select pg_temp.zero('delete from public.public_locations where id = ' || quote_literal(pg_temp.u(700)), '(b) N3: an ordinary account deletes 0 rows');
select pg_temp.back();
select pg_temp.login(1);
select pg_temp.noerr('delete from public.public_locations where id = ' || quote_literal(pg_temp.u(700)), '(b) N3: a platform admin deletes');
select pg_temp.back();

-- N4 · presentes por negocio
select pg_temp.login(6);
select pg_temp.chk(pg_temp.ids(pg_temp.u(600)) = array[pg_temp.u(6), pg_temp.u(7), pg_temp.u(8), pg_temp.u(9)], '(b) N4: from the main room: 6, 7 (other root room), 8 (sub-room) and 9, nobody else');
select pg_temp.chk((select id = pg_temp.u(6) from public.room_present_users(pg_temp.u(600)) limit 1), '(b) N4: the caller first');
select pg_temp.chk((select count(*) = 4 from public.room_present_users(pg_temp.u(600))), '(b) N4: 9 (present in two rooms) appears once');
select pg_temp.chk(pg_temp.u(10) <> all (pg_temp.ids(pg_temp.u(600))), '(b) N4: banned from the other room (present in main): hidden, the strictest option');
select pg_temp.chk(pg_temp.u(11) <> all (pg_temp.ids(pg_temp.u(600))), '(b) N4: banned from the whole venue (present in the other room): hidden');
select pg_temp.chk(pg_temp.u(12) <> all (pg_temp.ids(pg_temp.u(600))) and pg_temp.u(13) <> all (pg_temp.ids(pg_temp.u(600))) and pg_temp.u(14) <> all (pg_temp.ids(pg_temp.u(600)))
                   and pg_temp.u(15) <> all (pg_temp.ids(pg_temp.u(600))) and pg_temp.u(16) <> all (pg_temp.ids(pg_temp.u(600))), '(b) N4: suspended, incognito, blocked, expired and people of another venue stay hidden');
select pg_temp.chk(pg_temp.ids(pg_temp.u(603)) = '{}', '(b) N4: the room of another venue -> nothing (can_access_room)');
select pg_temp.back();
select pg_temp.login(7);
select pg_temp.chk(pg_temp.ids(pg_temp.u(601)) = array[pg_temp.u(6), pg_temp.u(7), pg_temp.u(8), pg_temp.u(9), pg_temp.u(14)] and (select id = pg_temp.u(7) from public.room_present_users(pg_temp.u(601)) limit 1), '(b) N4: from the other root room the same people, caller first (14 is visible: only 6 blocked 14)');
select pg_temp.chk(pg_temp.u(6) = any (pg_temp.ids(pg_temp.u(601))), '(b) N4: someone who did not block 14 does see 14 (the block is only between 6 and 14)');
select pg_temp.back();
select pg_temp.login(14);
select pg_temp.chk(pg_temp.u(6) <> all (pg_temp.ids(pg_temp.u(600))), '(b) N4: the blocked person does not see the blocker');
select pg_temp.back();
select pg_temp.login(8);
select pg_temp.chk(pg_temp.ids(pg_temp.u(602)) = array[pg_temp.u(6), pg_temp.u(7), pg_temp.u(8), pg_temp.u(9), pg_temp.u(14)], '(b) N4: from the sub-room the same people');
select pg_temp.back();
select pg_temp.login(13);
select pg_temp.chk(pg_temp.u(13) = any (pg_temp.ids(pg_temp.u(601))), '(b) N4: an incognito person sees themself');
select pg_temp.back();
select pg_temp.login(20);
select pg_temp.chk(pg_temp.ids(pg_temp.u(600)) = '{}' and pg_temp.ids(pg_temp.u(601)) = '{}', '(b) N4: without presence in the venue -> nothing (people are seen only from inside)');
select pg_temp.back();
select pg_temp.login(11);
select pg_temp.chk(pg_temp.ids(pg_temp.u(601)) = '{}', '(b) N4: someone banned from the venue gets nothing');
select pg_temp.back();
select pg_temp.login(4);
select pg_temp.chk(pg_temp.ids(pg_temp.u(600)) = array[pg_temp.u(6), pg_temp.u(7), pg_temp.u(8), pg_temp.u(9), pg_temp.u(14)], '(b) N4: the owner sees the same people');
select pg_temp.back();
select pg_temp.anon();
select pg_temp.err('select * from public.room_present_users(' || quote_literal(pg_temp.u(600)) || ')', 'permission denied', '(b) N4: anon cannot call it');
select pg_temp.back();
select pg_temp.chk((select count(*) = 1 from pg_proc where proname = 'room_present_users' and prosecdef and not has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute')
                      and pg_get_function_result(oid) = 'TABLE(id uuid, username text, display_name text, avatar_url text)'), '(b) N4: same signature and columns, definer, authenticated only');

-- N8 · admin_roles
select pg_temp.err('delete from public.admin_roles where role = ''super_admin''', 'last_super_admin', '(b) N8: the only super_admin row cannot be deleted');
select pg_temp.err('delete from auth.users where id = ' || quote_literal(pg_temp.u(21)), 'last_super_admin', '(b) N8: the only super_admin deleting the account is stopped (the error GoTrue turns into "Database error deleting user")');
select pg_temp.chk(exists (select 1 from public.admin_roles where user_id = pg_temp.u(21)) and exists (select 1 from auth.users where id = pg_temp.u(21)), '(b) N8: and the account and its role are still there');
select pg_temp.noerr('delete from auth.users where id = ' || quote_literal(pg_temp.u(2)), '(b) N8: an ops_admin deleting the account works');
select pg_temp.chk(pg_temp.nlogs('admin_role_deleted_outside_function', pg_temp.u(2)) = 1, '(b) N8: and the cascade leaves ONE trace');
select pg_temp.noerr('delete from auth.users where id = ' || quote_literal(pg_temp.u(19)), '(b) N8: a normal account deletes as before');
select pg_temp.chk(pg_temp.nlogs('admin_role_deleted_outside_function', pg_temp.u(19)) = 0, '(b) N8: with no admin trace');
insert into public.admin_roles (user_id, role) values (pg_temp.u(17), 'super_admin'), (pg_temp.u(22), 'ops_admin');
select pg_temp.login(21);
select pg_temp.noerr('select public.admin_revoke_role(' || quote_literal(pg_temp.u(17)) || ', ''super_admin'')', '(b) N8: admin_revoke_role still revokes a super_admin');
select pg_temp.noerr('select public.admin_revoke_role(' || quote_literal(pg_temp.u(22)) || ', ''ops_admin'')', '(b) N8: and an ops_admin');
select pg_temp.err('select public.admin_revoke_role(' || quote_literal(pg_temp.u(21)) || ', ''super_admin'')', 'invalid_target', '(b) N8: still not yourself (invalid_target)');
select pg_temp.err('delete from public.admin_roles where user_id = ' || quote_literal(pg_temp.u(1)), 'permission denied', '(b) N8: authenticated still has no direct DELETE (285)');
select pg_temp.back();
select pg_temp.chk(pg_temp.nlogs('admin_role_revoked', pg_temp.u(17)) = 1 and pg_temp.nlogs('admin_role_deleted_outside_function', pg_temp.u(17)) = 0, '(b) N8: through the function: exactly ONE row, the function''s own');
select pg_temp.chk(pg_temp.nlogs('admin_role_revoked', pg_temp.u(22)) = 1 and pg_temp.nlogs('admin_role_deleted_outside_function', pg_temp.u(22)) = 0, '(b) N8: same for the ops_admin');
select pg_temp.chk(coalesce(current_setting('app.admin_role_revoke', true), '') in ('', 'off'), '(b) N8: the transaction mark is switched off after the delete');
insert into public.admin_roles (user_id, role) values (pg_temp.u(17), 'super_admin');
select pg_temp.noerr('delete from public.admin_roles where user_id = ' || quote_literal(pg_temp.u(21)), '(b) N8: with another super_admin left the row can go (service/SQL)');
select pg_temp.chk(pg_temp.nlogs('admin_role_deleted_outside_function', pg_temp.u(21)) = 1, '(b) N8: and leaves one trace');
insert into public.admin_roles (user_id, role) values (pg_temp.u(21), 'super_admin');
select pg_temp.chk((select count(*) = 1 from pg_trigger where tgname = 'trg_admin_roles_guard_delete' and tgrelid = 'public.admin_roles'::regclass and not tgisinternal), '(b) N8: the trigger exists once');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.admin_roles_guard_delete()', 'execute') and not has_function_privilege('anon', 'public.admin_roles_guard_delete()', 'execute'), '(b) N8: the trigger function is not callable by clients');

-- N9a · pagos de afiliados
select pg_temp.chk((select position('for update' in lower(pg_get_functiondef(p.oid))) > 0 and position('status = ''pending''' in pg_get_functiondef(p.oid)) > 0 from pg_proc p where p.proname = 'record_affiliate_payout'), '(b) N9a: the body locks the commissions (FOR UPDATE) and the UPDATE checks pending');
select pg_temp.login(1);
select pg_temp.chk((select amount_cents = 1000 from public.record_affiliate_payout(pg_temp.u(900), array[pg_temp.u(910)], 'wire', 'r1', null)), '(b) N9a: pays only the commission asked for (1000)');
select pg_temp.err('select public.record_affiliate_payout(' || quote_literal(pg_temp.u(900)) || ', array[' || quote_literal(pg_temp.u(910)) || '::uuid], ''wire'', null, null)', 'no payable commissions', '(b) N9a: a second call for the same commission pays nothing (same error)');
select pg_temp.chk((select amount_cents = 1200 from public.record_affiliate_payout(pg_temp.u(900), null, 'wire', 'r2', null)), '(b) N9a: all the rest in one payout (500 + 700)');
select pg_temp.err('select public.record_affiliate_payout(' || quote_literal(pg_temp.u(900)) || ')', 'no payable commissions', '(b) N9a: nothing left to pay');
select pg_temp.back();
select pg_temp.chk((select count(*) = 3 and bool_and(payout_id is not null) from public.affiliate_commissions where affiliate_id = pg_temp.u(900) and status = 'paid'), '(b) N9a: the three commissions are paid, each linked to one payout');
select pg_temp.chk((select count(*) = 2 and sum(amount_cents) = 2200 from public.affiliate_payouts where affiliate_id = pg_temp.u(900)), '(b) N9a: two payouts, 2200 in total: nothing paid twice');
select pg_temp.chk(pg_temp.nlogs('affiliate_payout_recorded', pg_temp.u(900)) = 2, '(b) N9a: two log rows');
select pg_temp.login(3);
select pg_temp.err('select public.record_affiliate_payout(' || quote_literal(pg_temp.u(900)) || ')', 'not authorized', '(b) N9a: a normal user is still refused (same error)');
select pg_temp.back();

-- N9b · registro de afiliados
select pg_temp.login(1);
select pg_temp.noerr('insert into public.affiliates (id, affiliate_number, name, commission_pct, created_by) values (' || quote_literal(pg_temp.u(901)) || ', ''A289B'', ''Aff Two'', 12, ' || quote_literal(pg_temp.u(1)) || ')', '(b) N9b: an admin creates an affiliate');
select pg_temp.noerr('update public.affiliates set commission_pct = 15, tax_form_type = ''w9'' where id = ' || quote_literal(pg_temp.u(901)), '(b) N9b: and changes it');
select pg_temp.noerr('update public.affiliates set name = ''Aff Two Renamed'' where id = ' || quote_literal(pg_temp.u(901)), '(b) N9b: renames it');
select pg_temp.back();
select pg_temp.chk((select detail = 'number=A289B commission_pct=12.00 status=active' from public.security_logs where action = 'affiliate_created' and target_id = pg_temp.u(901)), '(b) N9b: the creation row has the same text as before');
select pg_temp.chk((select count(*) = 1 and bool_and(detail = 'commission_pct 12.00->15.00; tax_form_type -->w9') from public.security_logs where action = 'affiliate_updated' and target_id = pg_temp.u(901)), '(b) N9b: ONE update row (the rename leaves none), same text, a null tax form shown as -');

select 'MD5BEFORE|' || line from t_md5_a order by 1;
select 'MD5AFTER|' || line from t_md5_b order by 1;
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M9"; printf '\n$wrap$, %s);\n' "'(c) 289 applied a second time (idempotent)'"
cat <<'SQL'
create temp table t_md5_c on commit drop as select line from pg_temp.fnmd5();
create temp table t_acl_c on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_c, t_acl_c to public;
select pg_temp.chk(not exists (select line from t_md5_b except select line from t_md5_c) and not exists (select line from t_md5_c except select line from t_md5_b), '(c) re-apply: the same function bodies');
select pg_temp.chk(not exists (select line from t_acl_b except select line from t_acl_c) and not exists (select line from t_acl_c except select line from t_acl_b), '(c) re-apply: the same privileges and policy');
select pg_temp.chk((select count(*) = 1 from pg_trigger where tgname = 'trg_admin_roles_guard_delete' and not tgisinternal), '(c) re-apply: still one trigger');
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$R9"; printf '\n$wrap$, %s);\n' "'(c) rollback of 289 runs'"
cat "$R9"
cat <<'SQL'
create temp table t_md5_r on commit drop as select line from pg_temp.fnmd5();
create temp table t_def_r on commit drop as select pg_get_functiondef('public.resolve_venue_entry(text,text,text,text)'::regprocedure) as d;
create temp table t_acl_r on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_r, t_acl_r to public;
select pg_temp.chk(not exists (select line from t_md5_a except select line from t_md5_r) and not exists (select line from t_md5_r except select line from t_md5_a), '(c) rollback: the eight functions are byte-identical to before 289 (md5) and the new one is gone');
select pg_temp.chk(not exists (select line from t_acl_a except select line from t_acl_r) and not exists (select line from t_acl_r except select line from t_acl_a), '(c) rollback: same function privileges, same INSERT column grants, same policy as before');
select pg_temp.chk(has_table_privilege('authenticated', 'public.businesses', 'insert') and has_column_privilege('authenticated', 'public.businesses', 'subdomain', 'insert'), '(c) rollback: INSERT on businesses is a table privilege again');
select pg_temp.chk((select count(*) = 0 from pg_trigger where tgname = 'trg_admin_roles_guard_delete'), '(c) rollback: the admin_roles trigger is gone');
select pg_temp.chk((select count(*) = 18 from pg_temp.reslist()) and not exists (select * from t_res_a except select * from pg_temp.reslist()), '(c) rollback: resolver answers as at the start');
SQL
printf 'select pg_temp.run_mig($wrap$\n'; cat "$M9"; printf '\n$wrap$, %s);\n' "'(c) 289 applied again after the rollback'"
cat <<'SQL'
create temp table t_md5_d on commit drop as select line from pg_temp.fnmd5();
create temp table t_acl_d on commit drop as select line from pg_temp.acl_snapshot();
grant all on t_md5_d, t_acl_d to public;
select pg_temp.chk(not exists (select line from t_md5_b except select line from t_md5_d) and not exists (select line from t_md5_d except select line from t_md5_b), '(c) after the rollback: 289 gives the same bodies as the first time');
select pg_temp.chk(not exists (select line from t_acl_b except select line from t_acl_d) and not exists (select line from t_acl_d except select line from t_acl_b), '(c) after the rollback: and the same privileges');
select 'MD5ROLLED|' || line from t_md5_r order by 1;
select 'DEFA|' || regexp_replace(d, E'\n', E'\nDEFA|', 'g') from t_def_a;
select 'DEFR|' || regexp_replace(d, E'\n', E'\nDEFR|', 'g') from t_def_r;
select 'ACL_A|' || line from t_acl_a where line like 'businesses insert|subdomain%' or line like 'public_locations%' order by 1;
select 'ACL_B|' || line from t_acl_b where line like 'businesses insert|subdomain%' or line like 'public_locations%' order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR:|FATAL|psql:" | head -40
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
if [ -n "${SHOW_MD5:-}" ]; then echo "$OUT" | grep -E '^(MD5|ACL|DEF)' | sed -e 's/^/  /'; fi
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
