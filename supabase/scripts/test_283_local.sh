#!/usr/bin/env bash
# Prueba LOCAL de la migración 283 (seguridad L3-2: formato y nombres reservados de businesses.slug). TODO dentro de UNA transacción que
# termina en ROLLBACK (258…282 se aplican dentro). Orden: filas «legado» (slug malo y slug reservado) → la 283 debe FALLAR con mensaje claro y
# no dejar nada a medias → se corrige la fila mala → la 283 dos veces → su rollback → otra vez la 283. Solo contra el contenedor local.
#   bash supabase/scripts/test_283_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/283_security_l3_business_slug.sql"
R="$ROOT/supabase/rollbacks/283_security_l3_business_slug_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=282'); do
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
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2830000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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
-- runs a whole migration text and reports whether it raised (inside a sub-transaction: a failed run leaves nothing behind)
create function pg_temp.run_mig(sql text, expected text, n text) returns void language plpgsql as $$
begin
  execute sql;
  insert into t_out values (expected = '', n || case when expected = '' then '' else ' (no error)' end);
exception when others then
  insert into t_out values (expected <> '' and sqlerrm like '%' || expected || '%', n || ' [' || left(sqlerrm, 220) || ']');
end $$;
grant execute on all functions in schema pg_temp to public;

-- 1 = owner A, 2 = owner B
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u283' || n || '@example.com' from generate_series(1, 2) n;
insert into public.users (id, username) select pg_temp.u(n), 'u283_' || n from generate_series(1, 2) n on conflict (id) do nothing;

-- The plan limit (trg_enforce_business_limit) is not what is under test: off for this transaction only.
alter table public.businesses disable trigger trg_enforce_business_limit;

-- Legacy rows that exist BEFORE 283: a perfectly good one, a reserved one (valid format) and a bad-format one.
insert into public.businesses (id, owner_id, name, slug) values
  (pg_temp.u(100), pg_temp.u(1), 'Good',     'bar-283-good'),
  (pg_temp.u(101), pg_temp.u(1), 'Reserved', 'www'),
  (pg_temp.u(102), pg_temp.u(1), 'Bad',      'Bad Slug.com#');
create temp table t_pre on commit drop as select
  (select count(*) from pg_constraint where conname = 'businesses_slug_format') as has_check,
  (select count(*) from pg_trigger where tgname = 'trg_validate_business_slug') as has_trg,
  (select count(*) from pg_proc where proname = 'reserved_business_labels') as has_list;
SQL
  printf 'select pg_temp.run_mig($mig$\n'; cat "$M"; printf '\n$mig$, %s, %s);\n' "'businesses_slug_format: 1 existing business(es)'" "'283 refuses to run while a bad slug exists, with a readable message'"
  cat <<'SQL'
select pg_temp.chk((select has_check = 0 and has_trg = 0 and has_list = 0 from t_pre), '283 failed halfway: nothing left behind (no check, no trigger, no list)');
select pg_temp.chk((select count(*) = 0 from pg_constraint where conname = 'businesses_slug_format') and (select count(*) = 0 from pg_proc where proname = 'reserved_business_labels'), '283 failed halfway: still nothing behind after the error');
-- fix the bad row (the operator does this in production), then 283 applies with the reserved legacy row present
update public.businesses set slug = 'bar-283-fixed' where id = pg_temp.u(102);
SQL
  cat "$M" "$M"
  cat <<'SQL'
create temp table t_applied on commit drop as select
  (select convalidated from pg_constraint where conname = 'businesses_slug_format' and conrelid = 'public.businesses'::regclass) as validated,
  (select count(*) from pg_trigger where tgname = 'trg_validate_business_slug' and not tgisinternal) as trg;
SQL
cat <<'SQL'
select pg_temp.chk(coalesce((select validated from t_applied), false), '283 applies twice; the constraint ends validated');
select pg_temp.chk((select trg = 1 from t_applied), '283 twice: exactly one slug trigger');
select pg_temp.chk((select count(*) = 1 from public.businesses where slug = 'www'), 'the legacy reserved slug row is still there (not blocked, not changed)');

-- ───────── formats that must be accepted ─────────
select pg_temp.noerr(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'ok', %L)$q$, pg_temp.u(1), s), 'accepted: ' || left(s, 30) || case when length(s) > 30 then '… (' || length(s) || ')' else '' end)
  from unnest(array['bar-1','a','9','abc123','a-b','a--b', repeat('x', 63), 'x' || repeat('-', 61) || 'y', 'jchat-demo-lounge-y7of', 'seed-xyz']) s;

-- ───────── formats that must be refused (check_violation 23514) ─────────
select pg_temp.err(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'bad', %L)$q$, pg_temp.u(1), s), 'businesses_slug_format', 'refused format: ' || replace(left(s, 30), E'\n', '\n') || case when length(s) > 30 then '… (' || length(s) || ')' else '' end)
  from unnest(array['Bar','BAR-1','evil.com#','evil.com/','a.b','a/b','a@b','a b','-bar','bar-','-','', repeat('x', 64), 'ñandú','bar😀','a:443', E'a\nb', 'a\\b','user@evil.com']) s;

-- ───────── reserved names: new rows and changes refused, only exact names ─────────
select pg_temp.err(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'r', %L)$q$, pg_temp.u(1), s), 'slug_reserved', 'reserved at insert: ' || s)
  from unnest(array['www','app','api','admin','dashboard','mail','soporte','support','help','ayuda','static','cdn','assets','m','c','t','auth','login','pos','kds','superadmin','status','docs','blog','jchat','otunity']) s;
select pg_temp.noerr(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'near', %L)$q$, pg_temp.u(1), s), 'not reserved (only exact names): ' || s)
  from unnest(array['www-bar','my-app','admin-1','jchat-demo','mm','api2']) s;
select pg_temp.err(format($q$update public.businesses set slug = %L where id = %L$q$, 'admin', pg_temp.u(100)), 'slug_reserved', 'reserved on change of slug');
select pg_temp.noerr(format($q$update public.businesses set name = 'Renamed' where id = %L$q$, pg_temp.u(101)), 'legacy reserved row: other columns still update');
select pg_temp.noerr(format($q$update public.businesses set slug = 'www' where id = %L$q$, pg_temp.u(101)), 'legacy reserved row: the same slug set again is accepted');
select pg_temp.noerr(format($q$update public.businesses set slug = 'bar-283-new' where id = %L$q$, pg_temp.u(101)), 'legacy reserved row: moving to a good slug works');
select pg_temp.err(format($q$update public.businesses set slug = 'www' where id = %L$q$, pg_temp.u(101)), 'slug_reserved', 'and cannot go back to the reserved name');
select pg_temp.err(format($q$update public.businesses set slug = 'Evil.com#' where id = %L$q$, pg_temp.u(100)), 'businesses_slug_format', 'update to a bad format refused');

-- ───────── the owner changing the slug from the app (column grant UPDATE(slug) for authenticated) ─────────
select pg_temp.login(1);
select pg_temp.noerr(format($q$update public.businesses set slug = 'bar-283-owner' where id = %L$q$, pg_temp.u(100)), 'owner edits own slug to a good one');
select pg_temp.err(format($q$update public.businesses set slug = %L where id = %L$q$, 'evil.com#', pg_temp.u(100)), 'businesses_slug_format', 'owner cannot set evil.com#');
select pg_temp.err(format($q$update public.businesses set slug = %L where id = %L$q$, 'www', pg_temp.u(100)), 'slug_reserved', 'owner cannot take a reserved name');
reset role;

-- ───────── subdomain keeps its behaviour (same trigger, shared list) ─────────
select pg_temp.noerr(format($q$update public.businesses set subdomain = 'My-Bar' where id = %L$q$, pg_temp.u(100)), 'subdomain: valid, lowercased');
select pg_temp.chk((select subdomain = 'my-bar' from public.businesses where id = pg_temp.u(100)), 'subdomain: stored lowercase');
select pg_temp.err(format($q$update public.businesses set subdomain = 'www' where id = %L$q$, pg_temp.u(100)), 'subdomain_reserved', 'subdomain: reserved name refused');
select pg_temp.err(format($q$update public.businesses set subdomain = 'ab' where id = %L$q$, pg_temp.u(100)), 'subdomain_invalid', 'subdomain: 2 characters refused (its own, stricter rule)');
select pg_temp.err(format($q$update public.businesses set subdomain = 'a.b.c' where id = %L$q$, pg_temp.u(100)), 'subdomain_invalid', 'subdomain: dots refused');
select pg_temp.noerr(format($q$update public.businesses set subdomain = null where id = %L$q$, pg_temp.u(100)), 'subdomain: null accepted');

-- ───────── the shared list ─────────
select pg_temp.chk((select cardinality(public.reserved_business_labels()) = 26), 'list: 26 names (same as the inline list of the baseline)');
select pg_temp.chk(has_function_privilege('authenticated', 'public.reserved_business_labels()', 'execute') and has_function_privilege('service_role', 'public.reserved_business_labels()', 'execute'), 'list: callable by authenticated and service_role (the subdomain trigger runs as the caller)');

-- ───────── the rollback and the re-apply ─────────
SQL
  cat "$R"
  cat <<'SQL'
select pg_temp.chk((select count(*) = 0 from pg_constraint where conname = 'businesses_slug_format') and (select count(*) = 0 from pg_trigger where tgname = 'trg_validate_business_slug') and (select count(*) = 0 from pg_proc where proname in ('reserved_business_labels', 'validate_business_slug')), 'rollback removes the check, the trigger and both functions');
select pg_temp.noerr(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'rb', 'rb-www-ok')$q$, pg_temp.u(1)), 'after rollback: inserts work');
select pg_temp.noerr(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'rb', %L)$q$, pg_temp.u(1), 'Evil.com#'), 'after rollback: the old state (bad slug accepted) is back');
select pg_temp.err(format($q$update public.businesses set subdomain = 'www' where id = %L$q$, pg_temp.u(100)), 'subdomain_reserved', 'after rollback: subdomain still refuses reserved names (inline list)');
select pg_temp.noerr(format($q$update public.businesses set subdomain = 'my-bar' where id = %L$q$, pg_temp.u(100)), 'after rollback: subdomain still accepts a good one');
delete from public.businesses where slug = 'Evil.com#';
SQL
  cat "$M"
  cat <<'SQL'
select pg_temp.chk((select convalidated from pg_constraint where conname = 'businesses_slug_format' and conrelid = 'public.businesses'::regclass), 're-apply after rollback: validated again');
select pg_temp.err(format($q$insert into public.businesses (owner_id, name, slug) values (%L, 'x', 'Evil.com#')$q$, pg_temp.u(1)), 'businesses_slug_format', 're-apply: bad format refused again');
SQL
cat <<'SQL'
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
