#!/usr/bin/env bash
# Prueba LOCAL de la migración 308 (tamaño y cantidad de las direcciones de archivo al publicar). UNA transacción con ROLLBACK:
# aplica la 308 dos veces, prueba, rollback y vuelve a aplicar. No deja nada. Solo contra el contenedor local (con 306 y 307 ya aplicadas).
#   bash supabase/scripts/test_308_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/308_media_url_limits.sql"
R="$ROOT/supabase/rollbacks/308_media_url_limits_rollback.sql"

TMP=$(mktemp)
{
echo '\set ON_ERROR_STOP on'
echo 'begin;'
# Si la base local ya tiene la 308, primero se quita: así la prueba parte siempre del estado anterior.
cat "$R" 2>/dev/null
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop; grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
-- esta prueba mide longitudes con un servidor inventado y muchas publicaciones de la misma persona: la regla de origen (312) y el límite de ritmo
-- (311) se apagan solo dentro de esta transacción (se deshace)
do $d$ declare r record; begin
  for r in select tgrelid::regclass::text t, tgname from pg_trigger where tgname in ('trg_publish_media_source_guard', 'trg_publish_rate_limit') loop
    execute format('alter table %s disable trigger %I', r.t, r.tgname); end loop;
end $d$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3080000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3080000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.pad(prefix text, len int) returns text language sql as $$ select prefix || repeat('a', len - char_length(prefix)) $$;
-- ejecuta y devuelve 'ok', o 'sqlstate constraint' (o el mensaje si no es una restricción)
create function pg_temp.try(q text) returns text language plpgsql as $$
declare v_con text; v_n bigint;
begin
  execute q; get diagnostics v_n = row_count;
  return case when v_n = 0 then 'sin filas' else 'ok' end;
exception when others then
  get stacked diagnostics v_con = constraint_name;
  return sqlstate || ' ' || coalesce(nullif(v_con, ''), sqlerrm);
end $$;
create function pg_temp.expect(q text, want text, n text) returns void language plpgsql as $$
declare got text := pg_temp.try(q);
begin
  insert into t_out values (got = want, n || case when got = want then '' else ' [' || left(got, 200) || ']' end);
end $$;
create function pg_temp.as_user(n int) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true) $$;
grant execute on all functions in schema pg_temp to public;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u308' || n || '@example.com' from generate_series(1, 3) n;
insert into public.users (id, username) select pg_temp.u(n), 'u308_' || n from generate_series(1, 3) n on conflict (id) do nothing;
insert into public.businesses (id, owner_id, name, slug, status, plan) values (pg_temp.c(20), pg_temp.u(1), 'v308', 'v308-local', 'verified', 'business');
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.c(40), pg_temp.c(20), 'main', true);
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(50), pg_temp.u(1), pg_temp.u(2));
set local session_replication_role = origin;

-- ───────── 1. columnas de una dirección: valor normal, 2048, 2049 y caracteres de control; por INSERT y por UPDATE ─────────
create temp table t_col (tab text, col text, ins text, upd text) on commit drop;
insert into t_col values
 ('messages','media_url', $q$insert into public.messages (id, room_id, user_id, type, body, media_url) values (gen_random_uuid(), pg_temp.c(40), pg_temp.u(1), 'photo', 'x', %L)$q$,
                          $q$update public.messages set media_url = %L where id = pg_temp.c(101)$q$),
 ('dm_messages','media_url', $q$insert into public.dm_messages (conversation_id, sender_id, body, media_url) values (pg_temp.c(50), pg_temp.u(1), 'x', %L)$q$,
                             $q$update public.dm_messages set media_url = %L where id = pg_temp.c(102)$q$),
 ('dm_messages','voice_url', $q$insert into public.dm_messages (conversation_id, sender_id, body, voice_url) values (pg_temp.c(50), pg_temp.u(1), 'x', %L)$q$,
                             $q$update public.dm_messages set voice_url = %L where id = pg_temp.c(102)$q$),
 ('stories','media_url', $q$insert into public.stories (user_id, media_url) values (pg_temp.u(1), %L)$q$,
                         $q$update public.stories set media_url = %L where id = pg_temp.c(103)$q$),
 ('users','avatar_url', $q$update public.users set avatar_url = %L where id = pg_temp.u(3)$q$, $q$update public.users set avatar_url = %L where id = pg_temp.u(1)$q$),
 ('users','cover_url', $q$update public.users set cover_url = %L where id = pg_temp.u(3)$q$, $q$update public.users set cover_url = %L where id = pg_temp.u(1)$q$),
 ('match_photos','path', $q$insert into public.match_photos (user_id, path) values (pg_temp.u(1), %L)$q$,
                         $q$update public.match_photos set path = %L where id = pg_temp.c(104)$q$);
insert into public.messages (id, room_id, user_id, type, body) values (pg_temp.c(101), pg_temp.c(40), pg_temp.u(1), 'photo', 'x');
insert into public.dm_messages (id, conversation_id, sender_id, body) values (pg_temp.c(102), pg_temp.c(50), pg_temp.u(1), 'x');
insert into public.stories (id, user_id, media_url) values (pg_temp.c(103), pg_temp.u(1), 'https://h/s.jpg');
insert into public.match_photos (id, user_id, path) values (pg_temp.c(104), pg_temp.u(1), pg_temp.u(1) || '/m.jpg');

do $$
declare r record; op text; q text; ch int; base text := 'https://h.example/storage/v1/object/public/x/';
begin
  for r in select * from t_col loop
    foreach op in array array['insert','update'] loop
      q := case op when 'insert' then r.ins else r.upd end;
      base := 'https://h.example/storage/v1/object/public/x/' || op || '/';  -- match_photos.path es única
      perform pg_temp.expect(format(q, base || 'ok.jpg'), 'ok', format('1: %s.%s %s normal pasa', r.tab, r.col, op));
      perform pg_temp.expect(format(q, pg_temp.pad(base, 2048)), 'ok', format('1: %s.%s %s de 2048 pasa', r.tab, r.col, op));
      perform pg_temp.expect(format(q, pg_temp.pad(base, 2049)), format('23514 %s_%s_too_long', r.tab, r.col), format('1: %s.%s %s de 2049 se rechaza', r.tab, r.col, op));
      foreach ch in array array[1, 9, 10, 13, 27, 31, 127] loop
        perform pg_temp.expect(format(q, base || chr(ch) || 'x.jpg'), format('23514 %s_%s_control_chars', r.tab, r.col), format('1: %s.%s %s con control %s se rechaza', r.tab, r.col, op, ch));
      end loop;
    end loop;
  end loop;
end $$;
-- los caracteres que no son de control siguen pasando (espacios, acentos, emoji) y el tope cuenta caracteres, no bytes
select pg_temp.expect(format('update public.users set avatar_url = %L where id = pg_temp.u(1)', 'https://h/foto de María 😀.jpg'), 'ok', '1: espacios, acentos y emoji pasan');
select pg_temp.expect(format('update public.users set avatar_url = %L where id = pg_temp.u(1)', repeat('é', 2048)), 'ok', '1: 2048 caracteres de dos bytes pasan');
select pg_temp.expect('update public.users set avatar_url = null, cover_url = null where id = pg_temp.u(1)', 'ok', '1: vaciar avatar y portada sigue funcionando');

-- ───────── 2. listas: posts.media_urls ─────────
insert into public.posts (id, user_id, media_urls) values (pg_temp.c(105), pg_temp.u(1), '{}');
do $$
declare q text; op text; base text := 'https://h/storage/v1/object/public/post-media/x/';
begin
  foreach op in array array['insert','update'] loop
    q := case op when 'insert' then 'insert into public.posts (user_id, media_urls) values (pg_temp.u(1), %L::text[])'
                 else 'update public.posts set media_urls = %L::text[] where id = pg_temp.c(105)' end;
    perform pg_temp.expect(format(q, '{}'::text[]), 'ok', format('2: %s lista vacía pasa', op));
    perform pg_temp.expect(format(q, (select array_agg(base || g) from generate_series(1, 10) g)), 'ok', format('2: %s 10 elementos pasan', op));
    perform pg_temp.expect(format(q, (select array_agg(base || g) from generate_series(1, 11) g)), '23514 posts_media_urls_too_many_media', format('2: %s 11 elementos se rechazan', op));
    perform pg_temp.expect(format(q, array_fill(base, array[2, 6])), '23514 posts_media_urls_one_dimension', format('2: %s lista de dos dimensiones con 12 se rechaza', op));
    perform pg_temp.expect(format(q, array[array[base || 'a']]), '23514 posts_media_urls_one_dimension', format('2: %s lista de dos dimensiones con 1 se rechaza (la evidencia no la sabría leer)', op));
    perform pg_temp.expect(format(q, array[base || 'a', pg_temp.pad(base, 2048)]), 'ok', format('2: %s elemento de 2048 pasa', op));
    perform pg_temp.expect(format(q, array[base || 'a', pg_temp.pad(base, 2049)]), '23514 posts_media_url_too_long', format('2: %s elemento de 2049 se rechaza', op));
    perform pg_temp.expect(format(q, array[array[base, pg_temp.pad(base, 2049)]]), '23514 posts_media_url_too_long', format('2: %s elemento largo en dos dimensiones se rechaza', op));
    perform pg_temp.expect(format(q, array[base || 'a', base || chr(9) || 'b']), '23514 posts_media_url_control_chars', format('2: %s elemento con control se rechaza', op));
    perform pg_temp.expect(format(q, array[base || chr(127)]), '23514 posts_media_url_control_chars', format('2: %s elemento con DEL se rechaza', op));
  end loop;
end $$;

-- ───────── 3. messages.metadata ─────────
create function pg_temp.meta(bytes int) returns jsonb language sql as $$ select jsonb_build_object('k', repeat('a', bytes - octet_length(jsonb_build_object('k', '')::text))) $$;
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'text', 'x', pg_temp.meta(16384))$q$, 'ok', '3: metadata de 16384 bytes pasa');
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'text', 'x', pg_temp.meta(16385))$q$, '23514 messages_metadata_too_large', '3: metadata de 16385 bytes se rechaza');
select pg_temp.expect($q$update public.messages set metadata = pg_temp.meta(16385) where id = pg_temp.c(101)$q$, '23514 messages_metadata_too_large', '3: tampoco por UPDATE');
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'offer', 'x', pg_temp.meta(16385))$q$, '23514 messages_metadata_too_large', '3: ni en una oferta');
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'todos', 'x', pg_temp.meta(16385))$q$, '23514 messages_metadata_too_large', '3: un tipo que solo empieza por «tod» no se libra');
-- la oferta más grande que dejan los formularios (título 80, descuento 40, descripción 200), con caracteres de 4 bytes
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'offer', 'x', jsonb_build_object('offer_id', gen_random_uuid(), 'title', repeat('😀', 80), 'discount', repeat('😀', 40), 'description', repeat('😀', 200), 'expires_at', now(), 'offer_type', 'percentage', 'min_purchase_cents', 9999999999, 'created_by', gen_random_uuid(), 'business_id', gen_random_uuid()))$q$, 'ok', '3: la oferta más grande del formulario pasa');
-- Verdad o Reto: lo escribe el servidor y crece con los aplausos; queda fuera del tope
grant execute on function pg_temp.meta(int) to public;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select pg_temp.expect($q$select public.tod_post_message(pg_temp.c(40), pg_temp.u(1), 'tod_draw', 'x', pg_temp.meta(60000))$q$, 'ok', '3: el servidor publica un Verdad o Reto grande');
reset role;
insert into public.messages (id, room_id, user_id, type, body, metadata) values (pg_temp.c(106), pg_temp.c(40), pg_temp.u(1), 'tod_round', 'x', pg_temp.meta(16000));
select pg_temp.expect($q$select public.tod_patch_message(pg_temp.c(106), jsonb_build_object('applause', repeat('a', 40000)))$q$, 'ok', '3: y los aplausos lo pueden hacer crecer');

-- ───────── 4. las mismas reglas con la sesión de un cliente y con service_role ─────────
select pg_temp.as_user(1);
set local role authenticated;
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array['https://h/a.jpg'])$q$, 'ok', '4: cliente, publicación normal (la función de la restricción es ejecutable)');
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array_fill('https://h/a.jpg'::text, array[11]))$q$, '23514 posts_media_urls_too_many_media', '4: cliente, 11 fotos');
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array[pg_temp.pad('https://h/', 2049)])$q$, '23514 posts_media_url_too_long', '4: cliente, dirección larga en publicación');
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array[array['https://h/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/b.jpg']])$q$, '23514 posts_media_urls_one_dimension', '4: cliente, lista anidada (revisión independiente)');
select pg_temp.expect($q$insert into public.stories (user_id, media_url) values (pg_temp.u(1), pg_temp.pad('https://h/', 2049))$q$, '23514 stories_media_url_too_long', '4: cliente, historia');
select pg_temp.expect($q$update public.users set avatar_url = pg_temp.pad('https://h/', 2049) where id = pg_temp.u(1)$q$, '23514 users_avatar_url_too_long', '4: cliente, avatar por UPDATE directo');
select pg_temp.expect($q$update public.users set avatar_url = 'https://h/a.jpg' where id = pg_temp.u(1)$q$, 'ok', '4: cliente, avatar normal');
select pg_temp.expect($q$insert into public.dm_messages (conversation_id, sender_id, body, media_url) values (pg_temp.c(50), pg_temp.u(1), 'x', pg_temp.pad(pg_temp.c(50) || '/' || pg_temp.u(1) || '/', 2049))$q$, '23514 dm_messages_media_url_too_long', '4: cliente, foto de DM');
select pg_temp.expect($q$insert into public.dm_messages (conversation_id, sender_id, body, voice_url) values (pg_temp.c(50), pg_temp.u(1), 'x', pg_temp.c(50) || '/' || pg_temp.u(1) || '/v' || chr(10) || '.m4a')$q$, '23514 dm_messages_voice_url_control_chars', '4: cliente, nota de voz de DM');
select pg_temp.expect($q$insert into public.messages (room_id, user_id, type, body, metadata) values (pg_temp.c(40), pg_temp.u(1), 'text', 'x', pg_temp.meta(16385))$q$, '23514 messages_metadata_too_large', '4: cliente, metadata');
select pg_temp.expect($q$insert into public.match_photos (user_id, path) values (pg_temp.u(1), pg_temp.pad(pg_temp.u(1) || '/', 2049))$q$, '23514 match_photos_path_too_long', '4: cliente, foto de Match');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array['https://h/a.jpg'])$q$, 'ok', '4: service_role, publicación normal');
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array[pg_temp.pad('https://h/', 2049)])$q$, '23514 posts_media_url_too_long', '4: service_role tampoco se la salta');
reset role;

-- ───────── 5. los dos ataques de E6i §5 ─────────
select pg_temp.as_user(1);
set local role authenticated;
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), (select array_agg(repeat('%41/', 49000) || g) from generate_series(1, 6) g) || array['https://h/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/real.jpg'])$q$, '23514 posts_media_url_too_long', '5: las direcciones señuelo enormes ya no se pueden guardar');
reset role;
insert into storage.objects (bucket_id, name) values ('profile-media', pg_temp.u(1) || '/real.jpg');
select pg_temp.as_user(1);
set local role authenticated;
-- el peor caso que queda: 10 direcciones de 2048, la real al final y codificada
select pg_temp.expect($q$insert into public.posts (id, user_id, media_urls) values (pg_temp.c(107), pg_temp.u(1),
   (select array_agg(left('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/' || g || repeat('%41/', 600), 2048)) from generate_series(1, 9) g)
   || array[pg_temp.pad('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/r%65al.jpg?', 2048)])$q$, 'ok', '5: publicación con 10 direcciones al máximo');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
set local statement_timeout = '8s';
create temp table t_rep on commit drop as select public.report_content('post', pg_temp.c(107), 'child_safety', null) as id;
set local statement_timeout = 0;
reset role;
select pg_temp.chk(exists (select 1 from public.evidence_copy_queue q join t_rep on q.report_id = t_rep.id where q.bucket = 'profile-media' and q.path = pg_temp.u(1) || '/real.jpg'), '5: al reportarla, la evidencia real queda apuntada para copiarse');
select 'MEDIDA|caracteres de direcciones en la peor publicación: ' || sum(char_length(u)) || ' de 1000000' from public.posts p, unnest(p.media_urls) u where p.id = pg_temp.c(107);

-- ───────── 6. restricciones ─────────
select pg_temp.chk(count(*) = 19, '6: las 19 restricciones existen y están validadas') from pg_constraint
 where convalidated and conname in ('messages_media_url_too_long','messages_media_url_control_chars','messages_metadata_too_large',
  'dm_messages_media_url_too_long','dm_messages_media_url_control_chars','dm_messages_voice_url_too_long','dm_messages_voice_url_control_chars',
  'posts_media_urls_one_dimension','posts_media_urls_too_many_media','posts_media_url_too_long','posts_media_url_control_chars','stories_media_url_too_long','stories_media_url_control_chars',
  'users_avatar_url_too_long','users_avatar_url_control_chars','users_cover_url_too_long','users_cover_url_control_chars','match_photos_path_too_long','match_photos_path_control_chars');
delete from public.evidence_copy_queue;
SQL
# ───────── 7. rollback y volver a aplicar ─────────
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from pg_constraint where conname ~ '^(messages|dm_messages|posts|stories|users|match_photos)_.*(_too_long|_control_chars|_too_many_media|metadata_too_large|_one_dimension)$')
  and to_regprocedure('private.media_urls_within_limit(text[])') is null and to_regprocedure('private.media_urls_without_control_chars(text[])') is null, '7: el rollback quita las restricciones y las funciones');
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array_fill(pg_temp.pad('https://h/', 3000), array[11]))$q$, 'ok', '7: y todo queda como antes');
delete from public.posts where user_id = pg_temp.u(1) and cardinality(media_urls) = 11;
update public.messages set media_url = null, metadata = '{}' where user_id = pg_temp.u(1) and type not like 'tod\_%';
update public.users set avatar_url = null, cover_url = null where id in (pg_temp.u(1), pg_temp.u(3));
SQL
cat "$M" 2>/dev/null
cat <<'SQL'
select pg_temp.expect($q$insert into public.posts (user_id, media_urls) values (pg_temp.u(1), array_fill('https://h/a'::text, array[11]))$q$, '23514 posts_media_urls_too_many_media', '7: la 308 se aplica otra vez');
select 'MD5|' || p.oid::regprocedure || '|' || md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname in ('media_urls_within_limit','media_urls_without_control_chars') order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
echo "$OUT" | grep -E -A3 "ERROR|FATAL" | head -30
echo "$OUT" | grep -o 'MEDIDA|.*' | sed -e 's/^MEDIDA|/  medida: /'
echo "$OUT" | grep '^RESULT|FAIL|' | sed -e 's/^RESULT|FAIL|/  ✗ /' | head -40
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 prosrc (tras reaplicar): /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
[ "${VERBOSE:-0}" = 1 ] && echo "$OUT" | grep '^RESULT|ok|' | sed -e 's/^RESULT|ok|/  ✓ /'
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
