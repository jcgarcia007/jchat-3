#!/usr/bin/env bash
# Prueba LOCAL de la migración 311 (límite de ritmo al publicar). UNA transacción con ROLLBACK.
#   bash supabase/scripts/test_311_local.sh
set -u
source "$(dirname "$0")/_sqltest.sh"
M="$ROOT/supabase/migrations/311_publish_rate_limit.sql"
R="$ROOT/supabase/rollbacks/311_publish_rate_limit_rollback.sql"
TMP=$(mktemp)
{
sql_prelude
cat "$R" 2>/dev/null
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3110000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pg_temp.u(n)::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', '', true); perform set_config('request.jwt.claim.sub', '', true); perform set_config('request.jwt.claim.role', '', true); end $$;
-- inserta n filas de una en una como la persona p con RLS; devuelve cuántas entraron y el primer error
create function pg_temp.spam(p int, what text, n int) returns text language plpgsql as $$
declare ok int := 0; err text := ''; i int; q text;
begin
  perform pg_temp.login(p);
  q := case what
    when 'posts' then format('insert into public.posts (user_id, caption) values (%L, ''x'')', pg_temp.u(p))
    when 'posts_old' then format('insert into public.posts (user_id, caption, created_at) values (%L, ''x'', now() - interval ''2 days'')', pg_temp.u(p))
    when 'business' then format('insert into public.posts (user_id, business_id, caption) values (%L, %L, ''x'')', pg_temp.u(p), pg_temp.u(900))
    when 'stories' then format('insert into public.stories (user_id, media_url, expires_at) values (%L, %L, now() + interval ''1 day'')', pg_temp.u(p), 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(p) || '/s.jpg')
    when 'messages' then format('insert into public.messages (room_id, user_id, type, body) values (%L, %L, ''text'', ''x'')', pg_temp.u(901), pg_temp.u(p))
    when 'dm' then format('insert into public.dm_messages (conversation_id, sender_id, body) values (%L, %L, ''x'')', pg_temp.u(902), pg_temp.u(p))
  end;
  set local role authenticated;
  for i in 1 .. n loop
    begin execute q; ok := ok + 1;
    exception when others then err := sqlstate || ' ' || sqlerrm; exit; end;
  end loop;
  reset role;
  perform pg_temp.logout();
  return ok || ' ' || err;
end $$;
create function pg_temp.is(got text, want text, n text) returns void language plpgsql as $$
begin perform pg_temp.chk(trim(got) = want, n || case when trim(got) = want then '' else ' [' || got || ']' end); end $$;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u311' || n || '@example.com' from generate_series(1, 9) n;
insert into public.users (id, username) select pg_temp.u(n), 'u311_' || n from generate_series(1, 9) n on conflict (id) do nothing;
insert into public.businesses (id, owner_id, name, slug, status) values (pg_temp.u(900), pg_temp.u(3), 'b311', 'b311-test', 'verified');
insert into public.rooms (id, business_id, name) values (pg_temp.u(901), pg_temp.u(900), 'r311');
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.u(902), pg_temp.u(5), pg_temp.u(6));
set local session_replication_role = origin;

select pg_temp.is(pg_temp.spam(1, 'posts', 8), '5 P0001 rate_limit', 'publicaciones: 5 por minuto y la sexta da rate_limit');
select pg_temp.is(pg_temp.spam(2, 'posts', 1), '1', 'otra persona no se ve afectada');
select pg_temp.is(pg_temp.spam(3, 'business', 8), '5 P0001 rate_limit', 'publicaciones de local: mismo límite por persona');
select pg_temp.is(pg_temp.spam(4, 'posts_old', 8), '5 P0001 rate_limit', 'fechar hacia atrás no esquiva el límite');
select pg_temp.chk(not exists (select 1 from public.posts where user_id = pg_temp.u(4) and created_at < now() - interval '1 hour'), 'la fecha la pone el servidor');
select pg_temp.is(pg_temp.spam(1, 'stories', 15), '10 P0001 rate_limit', 'historias: 10 por minuto');
select pg_temp.is(pg_temp.spam(3, 'messages', 45), '40 P0001 rate_limit', 'mensajes de sala: 40 por minuto');
select pg_temp.is(pg_temp.spam(5, 'dm', 45), '40 P0001 rate_limit', 'mensajes directos: 40 por minuto');
select pg_temp.is(pg_temp.spam(6, 'dm', 2), '2', 'la otra persona de la conversación escribe igual');
-- un solo INSERT con muchas filas
grant execute on function pg_temp.u(int) to authenticated, service_role;
select pg_temp.login(7);
set local role authenticated;
select pg_temp.expect(format('insert into public.posts (user_id, caption) select %L, ''x'' from generate_series(1, 150)', pg_temp.u(7)), 'P0001 rate_limit', '150 publicaciones en una sola sentencia se rechazan');
reset role;
-- por una función security definer llamada por un cliente también cuenta
create function pg_temp.rpc_post() returns void language plpgsql security definer as $$ begin insert into public.posts (user_id, caption) values (auth.uid(), 'rpc'); end $$;
grant execute on function pg_temp.rpc_post() to authenticated;
set local role authenticated;
select pg_temp.expect('select pg_temp.rpc_post() from generate_series(1, 6)', 'P0001 rate_limit', 'una RPC no esquiva el límite');
reset role;
select pg_temp.logout();
-- tope diario: 40 publicaciones en 24 h, 60 historias
set local session_replication_role = replica;
insert into public.posts (user_id, caption, created_at) select pg_temp.u(8), 'x', now() - interval '2 hours' from generate_series(1, 39);
insert into public.posts (user_id, caption, created_at) select pg_temp.u(8), 'x', now() - interval '25 hours' from generate_series(1, 39);
insert into public.stories (user_id, media_url, expires_at, created_at) select pg_temp.u(8), 'https://h/s.jpg', now(), now() - interval '2 hours' from generate_series(1, 59);
set local session_replication_role = origin;
select pg_temp.is(pg_temp.spam(8, 'posts', 3), '1 P0001 rate_limit', 'publicaciones: tope de 40 en 24 h (las de ayer no cuentan)');
select pg_temp.is(pg_temp.spam(8, 'stories', 3), '1 P0001 rate_limit', 'historias: tope de 60 en 24 h');
-- servidor y semillas, sin límite
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true), set_config('request.jwt.claim.role', 'service_role', true);
select pg_temp.expect(format('insert into public.posts (user_id, caption, created_at) select %L, ''x'', now() - interval ''3 days'' from generate_series(1, 100)', pg_temp.u(9)), 'ok', 'service_role publica sin límite');
reset role;
select pg_temp.logout();
select pg_temp.chk((select count(*) from public.posts where user_id = pg_temp.u(9) and created_at < now() - interval '2 days') = 100, 'y conserva las fechas que pone');
select pg_temp.expect(format('insert into public.messages (room_id, user_id, type, body) select %L, %L, ''text'', ''x'' from generate_series(1, 100)', pg_temp.u(901), pg_temp.u(9)), 'ok', 'postgres (semillas) sin límite');

-- coste por inserción: persona con 40 publicaciones y 3000 mensajes recientes
set local session_replication_role = replica;
insert into public.messages (room_id, user_id, type, body, created_at) select pg_temp.u(901), pg_temp.u(2), 'text', 'x', now() - interval '1 hour' from generate_series(1, 3000);
set local session_replication_role = origin;
do $$
declare t0 timestamptz; ms numeric; i int;
begin
  t0 := clock_timestamp();
  for i in 1 .. 200 loop
    begin perform pg_temp.spam(2, 'messages', 1); raise exception 'deshacer'; exception when raise_exception then null; end;
  end loop;
  ms := extract(epoch from clock_timestamp() - t0) * 1000 / 200;
  raise notice 'MEDIDA|insert de un mensaje con RLS y disparadores: % ms de media', round(ms, 2);
end $$;
select 'MD5|' || p.oid::regprocedure || ' ' || md5(p.prosrc) from pg_proc p where p.proname = 'publish_rate_limit';
SQL
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
echo "select pg_temp.chk(not exists (select 1 from pg_trigger where tgname like 'trg_publish_rate_limit%') and to_regprocedure('private.publish_rate_limit()') is null, 'el rollback quita disparadores y función');"
cat "$M" 2>/dev/null
echo "select pg_temp.chk((select count(*) from pg_trigger where tgname = 'trg_publish_rate_limit') = 4, 'la 311 se vuelve a aplicar: 4 disparadores');"
echo "rollback;"
} > "$TMP"
run_sql "$TMP"; s=$?; rm -f "$TMP"; exit $s
