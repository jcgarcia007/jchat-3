#!/usr/bin/env bash
# Prueba LOCAL de las migraciones 306 (public_profiles respeta la privacidad) y 307 (límites de frecuencia). TODO dentro de UNA transacción que termina
# en ROLLBACK: cada migración se aplica dos veces (idempotente), se prueba como personas reales (request.jwt.claims + role authenticated), se aplica su
# rollback y se vuelve a aplicar. Solo contra el contenedor local. Parte de una base local con 245…305 aplicadas (la que deja loadtest/local-up.sh).
#   bash supabase/scripts/test_306_307_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M306="$ROOT/supabase/migrations/306_public_profiles_privacy.sql"
R306="$ROOT/supabase/rollbacks/306_public_profiles_privacy_rollback.sql"
M307="$ROOT/supabase/migrations/307_rate_limits.sql"
R307="$ROOT/supabase/rollbacks/307_rate_limits_rollback.sql"

TMP=$(mktemp)
{
cat <<'SQL'
\set ON_ERROR_STOP on
begin;
SQL
cat "$M306" "$M306" "$M307" "$M307"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
grant execute on function pg_temp.chk(boolean, text) to public;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3060000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
grant execute on function pg_temp.u(int) to public;
-- actuar como una persona (n) o sin sesión (null): claims + rol, como PostgREST
create function pg_temp.as_user(n int) returns void language plpgsql as $$
begin
  if n is null then
    perform set_config('request.jwt.claims', '', true);
  else
    perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  end if;
end $$;
grant execute on function pg_temp.as_user(int) to public;
-- una fila de public_profiles vista por n
create function pg_temp.pp(viewer int, target int) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform pg_temp.as_user(viewer);
  set local role authenticated;
  select to_jsonb(p) into r from public.public_profiles p where p.id = pg_temp.u(target);
  reset role;
  return r;
end $$;
SQL
cat <<'SQL'
-- ejecuta un INSERT como n; devuelve 'ok' o «mensaje:detail» del error (el bloque deshace solo ese INSERT, como una petición real)
create function pg_temp.try(n int, sql text) returns text language plpgsql as $$
declare d text;
begin
  perform pg_temp.as_user(n);
  execute sql;
  return 'ok';
exception when others then
  get stacked diagnostics d = pg_exception_detail;
  return sqlerrm || coalesce(':' || nullif(d, ''), '');
end $$;

-- personas 1..8
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u306_' || n || '@example.com' from generate_series(1, 8) n;
insert into public.users (id, username) select pg_temp.u(n), 'u306_' || n from generate_series(1, 8) n on conflict (id) do nothing;
-- 1 pública con bio y ciudad · 2 privada · 3 pública con «Mostrar ciudad» apagado · 4 la que mira · 5 privada a la que 4 sigue · 6 bloqueó a 4
update public.users set bio = 'bio' || substr(id::text, 36), city = 'city' || substr(id::text, 36), cover_url = 'cover', display_name = 'Name ' || substr(id::text, 36),
       is_private = false, privacy_settings = '{}'::jsonb where id in (select pg_temp.u(n) from generate_series(1, 8) n);
update public.users set is_private = true where id in (pg_temp.u(2), pg_temp.u(5));
update public.users set privacy_settings = '{"showCity": false}'::jsonb where id = pg_temp.u(3);
insert into public.follows (follower_id, following_id) values (pg_temp.u(4), pg_temp.u(5));
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.u(6), pg_temp.u(4));

-- ───────── 306. public_profiles ─────────
select pg_temp.chk((select array_agg(attname::text order by attnum) from pg_attribute where attrelid = 'public.public_profiles'::regclass and attnum > 0 and not attisdropped)
  = array['id','username','display_name','avatar_url','cover_url','bio','city','profile_theme_id','is_verified','is_private','created_at'], '306: mismas columnas en el mismo orden');
select pg_temp.chk(not has_table_privilege('anon', 'public.public_profiles', 'select') and has_table_privilege('authenticated', 'public.public_profiles', 'select'), '306: anon no la lee, authenticated sí');
select pg_temp.chk(pg_temp.pp(4, 1) ->> 'bio' is not null and pg_temp.pp(4, 1) ->> 'city' is not null and pg_temp.pp(4, 1) ->> 'cover_url' is not null, '306: cuenta pública: bio, ciudad y portada');
select pg_temp.chk(pg_temp.pp(4, 2) ->> 'display_name' is not null and pg_temp.pp(4, 2) ->> 'username' is not null, '306: cuenta privada: sigue saliendo su nombre y @');
select pg_temp.chk(pg_temp.pp(4, 2) ->> 'bio' is null and pg_temp.pp(4, 2) ->> 'city' is null and pg_temp.pp(4, 2) ->> 'cover_url' is null, '306: cuenta privada sin seguirla: sin bio, ciudad ni portada');
select pg_temp.chk(pg_temp.pp(4, 5) ->> 'bio' is not null and pg_temp.pp(4, 5) ->> 'city' is not null, '306: cuenta privada a la que sigo: bio y ciudad');
select pg_temp.chk(pg_temp.pp(4, 3) ->> 'bio' is not null and pg_temp.pp(4, 3) ->> 'city' is null, '306: «Mostrar ciudad» apagado: los demás no ven la ciudad');
select pg_temp.chk(pg_temp.pp(3, 3) ->> 'city' is not null, '306: «Mostrar ciudad» apagado: yo sí veo mi ciudad');
select pg_temp.chk(pg_temp.pp(2, 2) ->> 'bio' is not null and pg_temp.pp(2, 2) ->> 'city' is not null, '306: mi propia cuenta privada: todo');
select pg_temp.chk(pg_temp.pp(4, 6) ->> 'display_name' is not null and pg_temp.pp(4, 6) ->> 'bio' is null, '306: alguien que me bloqueó: nombre sí (listas), bio no');
select pg_temp.chk(pg_temp.pp(6, 4) ->> 'display_name' is not null and pg_temp.pp(6, 4) ->> 'bio' is null, '306: alguien a quien bloqueé: nombre sí (Bloqueados), bio no');
select pg_temp.chk(pg_temp.pp(null, 1) ->> 'bio' is not null and pg_temp.pp(null, 2) ->> 'bio' is null, '306: sin sesión (service_role): perfiles públicos sí, privados no');
select pg_temp.chk((select count(*) from (select pg_temp.as_user(4)) s, lateral (select 1 from public.public_profiles where id in (select pg_temp.u(n) from generate_series(1, 8) n)) x) = 8, '306: nadie desaparece de la vista');

-- ───────── 307. permisos ─────────
select pg_temp.as_user(null);
select pg_temp.chk(not has_table_privilege('authenticated', 'public.rate_limit_counters', 'select') and not has_table_privilege('anon', 'public.rate_limit_counters', 'select')
  and (select relrowsecurity from pg_class where oid = 'public.rate_limit_counters'::regclass), '307: contadores sin acceso para anon/authenticated y con RLS');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.rate_limit_hit(text,integer,integer)', 'execute') and not has_function_privilege('anon', 'public.rate_limit_hit(text,integer,integer)', 'execute'), '307: rate_limit_hit no se puede llamar desde la app');
select pg_temp.chk((select count(*) from pg_trigger where tgname like 'a_rate_limit_%' and not tgisinternal) = 10, '307: aplicada dos veces: 10 triggers, sin duplicados');
select pg_temp.chk((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.oid in ('public.rate_limit_hit(text,integer,integer)'::regprocedure, 'public.rate_limit_trigger()'::regprocedure)), '307: security definer con search_path vacío');

-- ───────── 307. mensajes del local: 30 por minuto ─────────
set local session_replication_role = replica;  -- el local de prueba sin los triggers de plan/slug (como en la 303)
insert into public.businesses (id, owner_id, name, slug, is_active) values (pg_temp.u(900), pg_temp.u(8), 'Bar 306', 't306', true);
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.u(901), pg_temp.u(900), 'Main', true);
set local session_replication_role = origin;
create temp table t_msg as
  select i, pg_temp.try(1, format('insert into public.messages (room_id, user_id, body) values (%L, %L, %L)', pg_temp.u(901), pg_temp.u(1), 'hola ' || i)) r
  from generate_series(1, 32) i;
select pg_temp.chk((select count(*) from t_msg where i <= 30 and r = 'ok') = 30, '307: los 30 primeros mensajes en un minuto pasan');
select pg_temp.chk((select r from t_msg where i = 31) = 'rate_limited:messages_min' and (select r from t_msg where i = 32) = 'rate_limited:messages_min', '307: el 31 y el 32 fallan con rate_limited:messages_min');
select pg_temp.chk((select count(*) from public.messages where user_id = pg_temp.u(1)) = 30, '307: solo quedan 30 mensajes guardados');
select pg_temp.chk(pg_temp.try(2, format('insert into public.messages (room_id, user_id, body) values (%L, %L, %L)', pg_temp.u(901), pg_temp.u(2), 'otra persona')) = 'ok', '307: el límite es por persona: otra persona sí escribe');
select pg_temp.chk(pg_temp.try(null, format('insert into public.messages (room_id, user_id, body) values (%L, %L, %L)', pg_temp.u(901), pg_temp.u(1), 'sistema')) = 'ok', '307: sin sesión (cron/service_role) no se limita');
select pg_temp.chk(pg_temp.try(2, format('insert into public.messages (room_id, user_id, body) values (%L, %L, %L)', pg_temp.u(901), pg_temp.u(1), 'a nombre de 1')) = 'ok', '307: una fila cuyo autor no es quien llama no cuenta para nadie');
select pg_temp.as_user(null);
select pg_temp.chk((select hits from public.rate_limit_counters where user_id = pg_temp.u(1) and bucket = 'messages_min') = 30, '307: el contador queda en 30 (los rechazados no suman)');
select pg_temp.chk((select hits from public.rate_limit_counters where user_id = pg_temp.u(1) and bucket = 'messages_hour') = 30, '307: el de la hora también cuenta');

-- ───────── 307. DMs: 30 por minuto ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.u(910), pg_temp.u(1), pg_temp.u(3));
create temp table t_dm as
  select i, pg_temp.try(3, format('insert into public.dm_messages (conversation_id, sender_id, body) values (%L, %L, %L)', pg_temp.u(910), pg_temp.u(3), 'dm ' || i)) r
  from generate_series(1, 31) i;
select pg_temp.chk((select count(*) from t_dm where i <= 30 and r = 'ok') = 30 and (select r from t_dm where i = 31) = 'rate_limited:dm_min', '307: DMs: 30 pasan, el 31 falla con rate_limited:dm_min');

-- ───────── 307. follows: 30 por minuto, y accept_follow_request no cuenta para quien acepta ─────────
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u306_' || n || '@example.com' from generate_series(100, 140) n;
insert into public.users (id, username) select pg_temp.u(n), 'u306_' || n from generate_series(100, 140) n on conflict (id) do nothing;
create temp table t_fol as
  select n, pg_temp.try(7, format('insert into public.follows (follower_id, following_id) values (%L, %L)', pg_temp.u(7), pg_temp.u(n))) r
  from generate_series(100, 131) n;
select pg_temp.chk((select count(*) from t_fol where r = 'ok') = 30 and (select count(*) from t_fol where r = 'rate_limited:follows_min') = 2, '307: follows: 30 pasan y los 2 siguientes fallan');

-- ───────── 307. reportes: 10 por hora ─────────
create temp table t_rep as
  select i, pg_temp.try(8, format('insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason) values (%L, %L, %L, %L, %L)',
    pg_temp.u(8), pg_temp.u(100 + i), 'user', pg_temp.u(100 + i), 'spam')) r
  from generate_series(1, 11) i;
select pg_temp.chk((select count(*) from t_rep where i <= 10 and r = 'ok') = 10 and (select r from t_rep where i = 11) = 'rate_limited:reports_hour', '307: reportes: 10 pasan, el 11 falla con rate_limited:reports_hour');

-- ───────── 307. limpieza de contadores viejos ─────────
select pg_temp.as_user(null);
insert into public.rate_limit_counters (user_id, bucket, window_start, hits) values (pg_temp.u(2), 'messages_min', now() - interval '3 days', 5);
select pg_temp.try(2, format('insert into public.messages (room_id, user_id, body) values (%L, %L, %L)', pg_temp.u(901), pg_temp.u(2), 'limpia'));
select pg_temp.as_user(null);
select pg_temp.chk(not exists (select 1 from public.rate_limit_counters where user_id = pg_temp.u(2) and window_start < now() - interval '2 days'), '307: los contadores de hace más de 2 días se borran');

-- ───────── rollbacks y reaplicación ─────────
SQL
cat "$R307" "$R306"
cat <<'SQL'
select pg_temp.chk(to_regclass('public.rate_limit_counters') is null and not exists (select 1 from pg_trigger where tgname like 'a_rate_limit_%'), 'rollback 307: sin tabla ni triggers');
select pg_temp.chk(pg_temp.pp(4, 2) ->> 'bio' is not null, 'rollback 306: la vista vuelve a la de la 245');
SQL
cat "$M306" "$M307"
cat <<'SQL'
select pg_temp.chk(pg_temp.pp(4, 2) ->> 'bio' is null and (select count(*) from pg_trigger where tgname like 'a_rate_limit_%') = 10, '306 y 307 se aplican otra vez tras el rollback');
select pg_temp.as_user(null);
select 'MD5|' || p.proname || '|' || md5(p.prosrc) from pg_proc p where p.oid in ('public.rate_limit_hit(text,integer,integer)'::regprocedure, 'public.rate_limit_trigger()'::regprocedure) order by 1;
select 'MD5|public_profiles|' || md5(pg_get_viewdef('public.public_profiles'::regclass));
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR|FATAL|psql:" | head -30
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 (tras reaplicar): /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
