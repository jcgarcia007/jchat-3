#!/usr/bin/env bash
# Prueba LOCAL de la migración 297 (la dirección legible de una mesa funciona con cualquier nombre). TODO en UNA transacción que termina en ROLLBACK.
# Las direcciones se generan con la librería del panel (web/lib/tableAddress.ts) y se leen con el analizador de la app instalada
# (mobile/utils/entryUrl.ts, sin modificar); lo que sale del analizador es lo que se pasa a resolve_venue_entry.
# Solo contra el contenedor local. Necesita web/node_modules.   bash supabase/scripts/test_297_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/297_venue_entry_by_table_code.sql"
R="$ROOT/supabase/rollbacks/297_venue_entry_by_table_code_rollback.sql"

# n|label|code — the SQL that checks each one is built from the panel library + the app parser
CHECKS=$(cd "$ROOT/web" && node --input-type=module -e '
import { loadTs } from "./scripts/_load-ts.mjs";
const { readableTableAddress } = await loadTs("lib/tableAddress.ts");
const { parseEntryUrl } = await loadTs("../mobile/utils/entryUrl.ts");
const cases = [["Table 1","aaa2"],["Mesa 1","bbb2"],["T1","ccc2"],["1","ddd2"],["VIP","eee2"],["Terraza Norte","fff2"],["🍺","ggg2"]];
cases.forEach(([label, code], i) => {
  const address = readableTableAddress(null, "t297-a", label, code);
  const e = parseEntryUrl("https://" + address);
  if (!e || e.kind !== "table") throw new Error("the app does not read " + address);
  const q = (v) => "\x27" + v.replaceAll("\x27", "\x27\x27") + "\x27";
  console.log(`select pg_temp.t_ok((select count(*) = 1 and min(table_label) = ${q(label)} and min(table_qr_token) = pg_temp.tok(${q(code)}) from public.resolve_venue_entry(${q(e.venue)}, ${q(e.label)}, ${q(e.code)})), ${q("a" + (i + 1) + " · " + label + " → " + address)});`);
});
') || { echo "could not build the addresses"; exit 2; }

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
select pg_temp.seed_user(n) from generate_series(1, 4) n;   -- 1 dueño A · 2 dueño B · 3 revisor · 4 cliente
create function pg_temp.a() returns uuid language sql as $$ select 'e2970000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.b() returns uuid language sql as $$ select 'e2970000-0000-4000-8000-0000000000b0'::uuid $$;
create function pg_temp.g() returns uuid language sql as $$ select 'e2970000-0000-4000-8000-0000000000c0'::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, is_active) values
 (pg_temp.a(), pg_temp.uid(1), 'T297 A', 't297-a', true), (pg_temp.b(), pg_temp.uid(2), 'T297 B', 't297-b', true), (pg_temp.g(), pg_temp.uid(2), 'T297 G', 't297-g', true);
set local session_replication_role = origin;
insert into public.rooms (business_id, name, is_main) values (pg_temp.a(), 'Main', true), (pg_temp.b(), 'Main', true), (pg_temp.g(), 'Main', true);
insert into public.tables (business_id, label, short_code, is_active) values
 (pg_temp.a(), 'Table 1', 'aaa2', true), (pg_temp.a(), 'Mesa 1', 'bbb2', true), (pg_temp.a(), 'T1', 'ccc2', true), (pg_temp.a(), '1', 'ddd2', true),
 (pg_temp.a(), 'VIP', 'eee2', true), (pg_temp.a(), 'Terraza Norte', 'fff2', true), (pg_temp.a(), '🍺', 'ggg2', true), (pg_temp.a(), 'Cerrada', 'hhh2', false),
 (pg_temp.b(), 'Mesa 1', 'jjj2', true), (pg_temp.g(), 'Table 1', 'kkk2', true);
insert into public.review_group_businesses (business_id, status) values (pg_temp.g(), 'active');
insert into public.review_group_members (user_id, kind, status) values (pg_temp.uid(3), 'reviewer', 'active');
update public.review_mode set enabled_until = now() + interval '1 day' where id;
create function pg_temp.as_anon() returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('request.jwt.claim.sub', '', true); set local role anon; end $$;
create function pg_temp.n(p_venue text, p_label text, p_code text) returns bigint language sql as $$
  select count(*) from public.resolve_venue_entry(p_venue, p_label, p_code) $$;
create function pg_temp.tok(p_code text) returns text language sql security definer as $$
  select qr_token from public.tables where short_code = p_code and business_id = pg_temp.a() $$;
grant execute on function pg_temp.tok(text), pg_temp.a(), pg_temp.b(), pg_temp.g(), pg_temp.n(text,text,text), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.as_anon(),
  pg_temp.t_ok(boolean,text,text) to anon, authenticated;
SQL
cat "$M"
echo "select pg_temp.as_anon();"
echo "$CHECKS"
cat <<'SQL'
select pg_temp.t_ok((select min(table_label) = 'VIP' from public.resolve_venue_entry('t297-a', 'loquesea', 'eee2')), 'b1 · código correcto con una etiqueta cualquiera → la mesa del código');
select pg_temp.t_ok((select min(table_label) = 'VIP' from public.resolve_venue_entry('t297-a', 'table1', 'EEE2')), 'b2 · el código de OTRA mesa del mismo local → esa otra mesa (y sin mirar mayúsculas)');
select pg_temp.t_ok(pg_temp.n('t297-a', 'mesa1', 'jjj2') = 0, 'b3 · el código de otro local → nada');
select pg_temp.t_ok(pg_temp.n('t297-a', 'table1', 'zzz9') = 0, 'b4 · código inexistente → nada');
select pg_temp.t_ok(pg_temp.n('t297-a', 'cerrada', 'hhh2') = 0, 'b5 · mesa inactiva → nada');
select pg_temp.t_ok(pg_temp.n('t297-g', 'table1', 'kkk2') = 0, 'b6 · local del grupo de prueba, anónimo → nada');
select pg_temp.t_ok((select count(*) = 1 and min(table_label) is null and min(table_qr_token) is null from public.resolve_venue_entry('t297-a')), 'b7 · solo el local: entra sin mesa, como antes');
select pg_temp.t_ok((select count(*) = 1 and min(table_label) is null from public.resolve_venue_entry('t297-a', 'table1', null)), 'b8 · etiqueta sin código: como antes (local sin mesa)');
select pg_temp.t_ok((select count(*) = 0 from public.resolve_venue_entry(p_token => 'no-existe')), 'b9 · un token de sala inventado → nada');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(4));
select pg_temp.t_ok(pg_temp.n('t297-g', 'table1', 'kkk2') = 0, 'b10 · grupo de prueba, cliente que no es miembro → nada');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(3));
select pg_temp.t_ok(pg_temp.n('t297-g', 'table1', 'kkk2') = 1, 'b11 · grupo de prueba, miembro → entra');
select pg_temp.as_service();
select pg_temp.t_ok(has_function_privilege('anon', 'public.resolve_venue_entry(text,text,text,text)', 'execute') and has_function_privilege('authenticated', 'public.resolve_venue_entry(text,text,text,text)', 'execute')
  and (select prosecdef and provolatile = 's' and proconfig is not null from pg_proc where oid = 'public.resolve_venue_entry(text,text,text,text)'::regprocedure), 'b12 · mismos permisos, SECURITY DEFINER, STABLE, search_path fijo');
SQL
echo "-- rollback"
cat "$M"
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.n('t297-a', 'table1', 'aaa2') = 0 and pg_temp.n('t297-a', '1', 'bbb2') = 1, 'c1 · rollback: vuelve a comparar la etiqueta');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.n('t297-a', 'table1', 'aaa2') = 1, 'c2 · 297 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
