#!/usr/bin/env bash
# Prueba LOCAL de la migración 304 (los archivos de una conversación de DM se encolan para borrarse al borrarse la conversación). TODO dentro de UNA
# transacción que termina en ROLLBACK: la 304 se aplica dos veces (idempotente), se prueba, se aplica su rollback y se vuelve a aplicar. Solo contra el
# contenedor local. Parte de una base local con 245…303 aplicadas (la que deja loadtest/local-up.sh).
#   bash supabase/scripts/test_304_local.sh
# La prueba de punta a punta con las funciones reales y el Storage real es supabase/scripts/test_304_e2e_local.mjs.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M304="$ROOT/supabase/migrations/304_dm_media_purge_on_conversation_delete.sql"
R304="$ROOT/supabase/rollbacks/304_dm_media_purge_on_conversation_delete_rollback.sql"

TMP=$(mktemp)
{
cat <<'SQL'
\set ON_ERROR_STOP on
begin;
SQL
cat "$M304"
cat "$M304"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
grant execute on function pg_temp.chk(boolean, text) to public;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3040000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3040000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- objetos en el bucket: n = (bucket, ruta)
create function pg_temp.obj(b text, p text) returns void language sql as $$ insert into storage.objects (bucket_id, name) values (b, p) $$;
create function pg_temp.queued(conv uuid) returns int language sql as $$ select count(*)::int from public.chat_media_purge_queue where bucket = 'dm-media' and path like conv::text || '/%' $$;

-- personas: 1..7 y 100..124 (para el volumen)
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u304' || n || '@example.com' from (select generate_series(1, 7) n union select generate_series(100, 124)) s;
insert into public.users (id, username) select pg_temp.u(n), 'u304_' || n from (select generate_series(1, 7) n union select generate_series(100, 124)) s on conflict (id) do nothing;
create temp table biz as select id from public.businesses order by created_at limit 1;
grant all on biz to public;

-- ───────── 1. el trigger y los permisos ─────────
select pg_temp.chk(exists (select 1 from pg_trigger t where t.tgrelid = 'public.dm_conversations'::regclass and t.tgname = 'dm_conversations_enqueue_media' and not t.tgisinternal and (t.tgtype & 1) = 1 and (t.tgtype & 2) = 0 and (t.tgtype & 8) = 8), '1: trigger AFTER DELETE por fila en dm_conversations');
select pg_temp.chk((select count(*) from pg_trigger t where t.tgrelid = 'public.dm_conversations'::regclass and t.tgname = 'dm_conversations_enqueue_media') = 1, '1: aplicada dos veces: un solo trigger');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.dm_conversations_enqueue_media()', 'execute') and not has_function_privilege('anon', 'public.dm_conversations_enqueue_media()', 'execute'), '1: la función del trigger no es ejecutable por anon ni authenticated');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.chat_media_paths_in_use(text,text[])', 'execute') and has_function_privilege('service_role', 'public.chat_media_paths_in_use(text,text[])', 'execute'), '1: chat_media_paths_in_use sigue solo para service_role');

-- ───────── 2. borrar una conversación encola TODOS los archivos de su carpeta (de las dos personas) y solo esos ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(1), pg_temp.u(1), pg_temp.u(2)), (pg_temp.c(2), pg_temp.u(3), pg_temp.u(4));
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(1) || '/a.jpg');
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(2) || '/b.jpg');
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(2) || '/b.m4a');
select pg_temp.obj('dm-media', pg_temp.c(2) || '/' || pg_temp.u(3) || '/c.jpg');                  -- otra conversación: no se toca
select pg_temp.obj('post-media', pg_temp.c(1) || '/' || pg_temp.u(1) || '/x.jpg');                -- otro bucket con la misma ruta: no se toca
select pg_temp.obj('dm-media', pg_temp.c(1)::text || '0/' || pg_temp.u(1) || '/n.jpg');           -- el «0» que cierra el rango no es de la conversación
delete from public.dm_conversations where id = pg_temp.c(1);
select pg_temp.chk(pg_temp.queued(pg_temp.c(1)) = 3, '2: se encolan los 3 archivos de la conversación (2 de B, 1 de A)');
select pg_temp.chk((select count(*) from public.chat_media_purge_queue where bucket = 'dm-media' and path like pg_temp.c(1)::text || '/' || pg_temp.u(2) || '/%') = 2, '2: entre ellos los 2 de la OTRA persona (la que la 258 no lista)');
select pg_temp.chk(pg_temp.queued(pg_temp.c(2)) = 0, '2: la otra conversación no se encola');
select pg_temp.chk(not exists (select 1 from public.chat_media_purge_queue where bucket <> 'dm-media' and path like pg_temp.c(1)::text || '/%'), '2: nada de otros buckets');
select pg_temp.chk(not exists (select 1 from public.chat_media_purge_queue where path like pg_temp.c(1)::text || '0/%'), '2: un nombre que solo empieza igual que el id no entra en el rango');
select pg_temp.chk((select count(*) from storage.objects where bucket_id = 'dm-media' and name like pg_temp.c(1)::text || '/%') = 3, '2: el trigger NO borra los archivos (los borra la edge function)');
-- idempotente: la fila ya existe
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(3), pg_temp.u(1), pg_temp.u(3));
select pg_temp.obj('dm-media', pg_temp.c(3) || '/' || pg_temp.u(3) || '/d.jpg');
insert into public.chat_media_purge_queue (bucket, path) values ('dm-media', pg_temp.c(3) || '/' || pg_temp.u(3) || '/d.jpg');
delete from public.dm_conversations where id = pg_temp.c(3);
select pg_temp.chk(pg_temp.queued(pg_temp.c(3)) = 1, '2: si la fila ya estaba en la cola no se duplica ni falla');

-- ───────── 3. nunca bloquea el borrado: si el encolado falla, la conversación y la cuenta se borran igual ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(4), pg_temp.u(5), pg_temp.u(6));
select pg_temp.obj('dm-media', pg_temp.c(4) || '/' || pg_temp.u(6) || '/e.jpg');
alter table public.chat_media_purge_queue rename to chat_media_purge_queue_off;
delete from public.dm_conversations where id = pg_temp.c(4);
alter table public.chat_media_purge_queue_off rename to chat_media_purge_queue;
select pg_temp.chk(not exists (select 1 from public.dm_conversations where id = pg_temp.c(4)), '3: con la cola rota, la conversación se borra igual (solo un WARNING)');
select pg_temp.chk(pg_temp.queued(pg_temp.c(4)) = 0, '3: (y nada quedó a medias en la cola)');

-- ───────── 4. el camino de la cuenta: borrar la fila de public.users arrastra la conversación por la FK ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(5), pg_temp.u(7), pg_temp.u(5));
select pg_temp.obj('dm-media', pg_temp.c(5) || '/' || pg_temp.u(5) || '/f.jpg');
select pg_temp.obj('dm-media', pg_temp.c(5) || '/' || pg_temp.u(7) || '/g.jpg');
delete from public.users where id = pg_temp.u(7);
select pg_temp.chk(not exists (select 1 from public.dm_conversations where id = pg_temp.c(5)), '4: la FK en cascada borró la conversación al borrar la cuenta');
select pg_temp.chk(pg_temp.queued(pg_temp.c(5)) = 2, '4: ...y los 2 archivos (el de la cuenta y el de la otra persona) quedaron en la cola');

-- ───────── 5. chat_media_paths_in_use: dm-media y lo de antes ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(6), pg_temp.u(1), pg_temp.u(2));
set local session_replication_role = replica;
insert into public.dm_messages (id, conversation_id, sender_id, media_url, voice_url, voice_duration_s) values
  (pg_temp.c(60), pg_temp.c(6), pg_temp.u(1), pg_temp.c(6) || '/' || pg_temp.u(1) || '/live.jpg', null, null),
  (pg_temp.c(61), pg_temp.c(6), pg_temp.u(2), null, pg_temp.c(6) || '/' || pg_temp.u(2) || '/live.m4a', 5);
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(62), pg_temp.u(1), pg_temp.u(2), 'dm_message', pg_temp.c(61), 'harassment', 'pending',
   jsonb_build_object('media_url', pg_temp.c(7) || '/' || pg_temp.u(2) || '/held.jpg')),
  (pg_temp.c(63), pg_temp.u(1), pg_temp.u(2), 'dm_message', pg_temp.c(61), 'spam', 'dismissed',
   jsonb_build_object('media_url', pg_temp.c(7) || '/' || pg_temp.u(2) || '/closed.jpg'));
set local session_replication_role = origin;
select pg_temp.chk((select array_agg(x order by x) from public.chat_media_paths_in_use('dm-media', array[
    pg_temp.c(6) || '/' || pg_temp.u(1) || '/live.jpg', pg_temp.c(6) || '/' || pg_temp.u(2) || '/live.m4a',
    pg_temp.c(7) || '/' || pg_temp.u(2) || '/held.jpg', pg_temp.c(7) || '/' || pg_temp.u(2) || '/closed.jpg', pg_temp.c(7) || '/' || pg_temp.u(2) || '/free.jpg']) x)
  = array[pg_temp.c(6) || '/' || pg_temp.u(1) || '/live.jpg', pg_temp.c(6) || '/' || pg_temp.u(2) || '/live.m4a', pg_temp.c(7) || '/' || pg_temp.u(2) || '/held.jpg']::text[],
  '5: en uso en dm-media: un DM vivo (foto y voz) y un reporte en hold; NO un reporte cerrado ni un archivo libre');
-- reporte automático de la moderación de fotos de DM: el snapshot lleva conversation_id y NO la ruta (hallazgo 1 de la revisión independiente)
set local session_replication_role = replica;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot)
  values (pg_temp.c(65), null, pg_temp.u(2), 'dm_message', pg_temp.c(66), 'sexual_content', 'pending', jsonb_build_object('conversation_id', pg_temp.c(11), 'media', 'dm-media (private bucket)'));
set local session_replication_role = origin;
select pg_temp.chk((select array_agg(x) from public.chat_media_paths_in_use('dm-media', array[pg_temp.c(11) || '/' || pg_temp.u(2) || '/auto.jpg', pg_temp.c(12) || '/' || pg_temp.u(2) || '/other.jpg']) x) = array[pg_temp.c(11) || '/' || pg_temp.u(2) || '/auto.jpg']::text[], '5: un reporte automático en hold retiene la carpeta de su conversación (y solo esa)');
select pg_temp.chk(not exists (select 1 from public.chat_media_paths_in_use('post-media', array[pg_temp.c(6) || '/' || pg_temp.u(1) || '/live.jpg'])), '5: la rama de dm-media no se cuela en otros buckets');
select pg_temp.chk(not exists (select 1 from public.chat_media_paths_in_use('voice-notes', array['room/x/y/z.m4a'])), '5: voice-notes sin referencia: nada en uso (como en la 278)');

-- ───────── 6. salir del local (Match): la conversación efímera sin reporte se borra y se encola; la que tiene un reporte en hold se queda ─────────
insert into public.dm_conversations (id, user_a, user_b, ephemeral_business_id)
  select pg_temp.c(9), pg_temp.u(1), pg_temp.u(4), id from biz
  union all select pg_temp.c(10), pg_temp.u(1), pg_temp.u(6), id from biz;
select pg_temp.obj('dm-media', pg_temp.c(9) || '/' || pg_temp.u(4) || '/m.jpg');
select pg_temp.obj('dm-media', pg_temp.c(10) || '/' || pg_temp.u(6) || '/h.jpg');
set local session_replication_role = replica;
insert into public.dm_messages (id, conversation_id, sender_id, media_url) values (pg_temp.c(100), pg_temp.c(10), pg_temp.u(6), pg_temp.c(10) || '/' || pg_temp.u(6) || '/h.jpg');
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot)
  values (pg_temp.c(64), pg_temp.u(1), pg_temp.u(6), 'dm_message', pg_temp.c(100), 'harassment', 'pending', jsonb_build_object('media_url', pg_temp.c(10) || '/' || pg_temp.u(6) || '/h.jpg'));
set local session_replication_role = origin;
select public.match_wipe_user_venue(pg_temp.u(1), (select id from biz));
select pg_temp.chk(not exists (select 1 from public.dm_conversations where id = pg_temp.c(9)) and pg_temp.queued(pg_temp.c(9)) = 1, '6: match_wipe_user_venue: la conversación efímera se borra y su archivo (de la otra persona) queda encolado');
select pg_temp.chk(exists (select 1 from public.dm_conversations where id = pg_temp.c(10)) and pg_temp.queued(pg_temp.c(10)) = 0, '6: una conversación con un mensaje reportado en hold NO se borra y no se encola nada (la 272 sigue igual)');

-- ───────── 7. coste: 300 conversaciones de golpe (25 personas, todas las parejas), 2 archivos cada una ─────────
insert into public.dm_conversations (id, user_a, user_b)
  select ('c3041000-0000-4000-8000-' || lpad(row_number() over ()::text, 12, '0'))::uuid, pg_temp.u(a.n), pg_temp.u(b.n)
    from generate_series(100, 124) a(n) join generate_series(100, 124) b(n) on a.n < b.n;
insert into storage.objects (bucket_id, name)
  select 'dm-media', c.id || '/' || c.user_a || '/f.jpg' from public.dm_conversations c where c.id::text like 'c3041000%'
  union all select 'dm-media', c.id || '/' || c.user_b || '/f.jpg' from public.dm_conversations c where c.id::text like 'c3041000%';
select pg_temp.chk((select count(*) from public.dm_conversations where id::text like 'c3041000%') = 300 and (select count(*) from storage.objects where name like 'c3041000%') = 600, '7: 300 conversaciones y 600 archivos de prueba');
create temp table t_time (with_ms numeric, without_ms numeric) on commit drop;
grant all on t_time to public;
do $$
declare t0 timestamptz; t1 timestamptz; t2 timestamptz;
begin
  -- con el trigger
  t0 := clock_timestamp();
  delete from public.dm_conversations where id::text like 'c3041000%' and user_a in (select pg_temp.u(n) from generate_series(100, 111) n);
  t1 := clock_timestamp();
  -- sin el trigger (las que quedan)
  alter table public.dm_conversations disable trigger dm_conversations_enqueue_media;
  delete from public.dm_conversations where id::text like 'c3041000%';
  t2 := clock_timestamp();
  alter table public.dm_conversations enable trigger dm_conversations_enqueue_media;
  insert into t_time values (round(extract(epoch from t1 - t0) * 1000, 1), round(extract(epoch from t2 - t1) * 1000, 1));
end $$;
select pg_temp.chk((select count(*) from public.chat_media_purge_queue where path like 'c3041000%') > 0, '7: el trigger encoló los archivos de las conversaciones borradas con él');
select pg_temp.chk((select with_ms < 3000 from t_time), '7: borrar 156 conversaciones con el trigger tarda ' || (select with_ms from t_time) || ' ms (las otras 144 sin trigger: ' || (select without_ms from t_time) || ' ms)');
SQL
cat <<'SQL'
set local enable_seqscan = off;
-- el plan de la consulta del trigger usa índice (con enable_seqscan = off; con tan pocas filas el planificador local elegiría un barrido)
create function pg_temp.plan_text(q text) returns text language plpgsql as $$
declare r text; out text := '';
begin
  for r in execute 'explain (costs off) ' || q loop out := out || r || ' / '; end loop;
  return out;
end $$;
select pg_temp.chk(pg_temp.plan_text($q$select o.bucket_id, o.name from storage.objects o where o.bucket_id = 'dm-media' and o.name collate "C" >= 'c3040000-0000-4000-8000-000000000001/' and o.name collate "C" < 'c3040000-0000-4000-8000-0000000000010'$q$) ~ 'Index.*Scan', '7: la consulta del trigger usa un índice de storage.objects, no un barrido');
set local enable_seqscan = on;

-- ───────── 8. el rollback deja la 278 y vuelve a aplicarse ─────────
SQL
cat "$R304"
cat <<'SQL'
select pg_temp.chk(not exists (select 1 from pg_trigger where tgrelid = 'public.dm_conversations'::regclass and tgname = 'dm_conversations_enqueue_media') and to_regprocedure('public.dm_conversations_enqueue_media()') is null, '8: rollback: el trigger y su función ya no están');
select pg_temp.chk(pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) not like '%dm_messages%', '8: rollback: chat_media_paths_in_use vuelve al cuerpo de la 278');
SQL
cat "$M304"
cat <<'SQL'
select pg_temp.chk(exists (select 1 from pg_trigger where tgrelid = 'public.dm_conversations'::regclass and tgname = 'dm_conversations_enqueue_media') and pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) like '%dm_messages%', '8: la 304 se aplica otra vez tras el rollback');

select 'MD5|' || p.proname || '|' || md5(p.prosrc) from pg_proc p where p.oid in ('public.dm_conversations_enqueue_media()'::regprocedure, 'public.chat_media_paths_in_use(text,text[])'::regprocedure) order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR|FATAL|psql:" | head -30
echo "$OUT" | grep -E "^WARNING:.*dm_conversations_enqueue_media" | head -3
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 prosrc (tras reaplicar): /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
