#!/usr/bin/env bash
# Prueba LOCAL de la migración 305 (evidencia de los reportes automáticos de fotos de DM). TODO dentro de UNA transacción que termina en ROLLBACK: aplica la 305 dos
# veces (idempotente), prueba, aplica su rollback y la vuelve a aplicar. Solo contra el contenedor local; parte de una base local con 245…304 aplicadas.
#   bash supabase/scripts/test_305_local.sh
# La prueba de punta a punta con delete-account real y el Storage real es supabase/scripts/test_305_e2e_local.mjs.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/305_auto_report_evidence.sql"
R="$ROOT/supabase/rollbacks/305_auto_report_evidence_rollback.sql"

TMP=$(mktemp)
{
echo '\set ON_ERROR_STOP on'
echo 'begin;'
cat "$M"
cat "$M"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3050000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3050000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.obj(b text, p text) returns void language sql as $$ insert into storage.objects (bucket_id, name) values (b, p) $$;
create function pg_temp.heldn(u uuid) returns int language sql as $$ select count(*)::int from public.user_held_evidence(u) $$;

insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u305' || n || '@example.com' from generate_series(1, 6) n;
insert into public.users (id, username) select pg_temp.u(n), 'u305_' || n from generate_series(1, 6) n on conflict (id) do nothing;

-- ───────── 1. permisos y bucket privado ─────────
select pg_temp.chk(not has_function_privilege('authenticated', 'public.user_held_evidence(uuid)', 'execute') and not has_function_privilege('anon', 'public.user_held_evidence(uuid)', 'execute') and has_function_privilege('service_role', 'public.user_held_evidence(uuid)', 'execute'), '1: user_held_evidence solo para service_role');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.chat_media_paths_in_use(text,text[])', 'execute') and has_function_privilege('service_role', 'public.chat_media_paths_in_use(text,text[])', 'execute'), '1: chat_media_paths_in_use solo para service_role');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.retention_purge()', 'execute') and not has_function_privilege('anon', 'public.retention_purge()', 'execute') and has_function_privilege('service_role', 'public.retention_purge()', 'execute'), '1: retention_purge solo para service_role');
select pg_temp.chk(not has_function_privilege('authenticated', 'public.dm_photo_set_verdict(uuid,text,jsonb)', 'execute') and not has_function_privilege('anon', 'public.dm_photo_set_verdict(uuid,text,jsonb)', 'execute') and has_function_privilege('service_role', 'public.dm_photo_set_verdict(uuid,text,jsonb)', 'execute'), '1: dm_photo_set_verdict solo para service_role');
select pg_temp.chk((select public = false from storage.buckets where id = 'report-evidence'), '1: el bucket report-evidence es privado');
select pg_temp.chk(not exists (select 1 from pg_policy p where p.polrelid = 'storage.objects'::regclass and (coalesce(pg_get_expr(p.polqual, p.polrelid), '') || coalesce(pg_get_expr(p.polwithcheck, p.polrelid), '')) like '%report-evidence%'), '1: ninguna política de storage.objects menciona report-evidence (sin acceso para anon ni authenticated)');

-- ───────── 2. dm_photo_set_verdict ─────────
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(1), pg_temp.u(1), pg_temp.u(2));
set local session_replication_role = replica;
insert into public.dm_messages (id, conversation_id, sender_id, media_url, media_moderation) values
  (pg_temp.c(11), pg_temp.c(1), pg_temp.u(1), pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg', 'pending'),
  (pg_temp.c(12), pg_temp.c(1), pg_temp.u(1), 'https://example.com/x.jpg', 'pending'),
  (pg_temp.c(13), pg_temp.c(1), pg_temp.u(1), pg_temp.c(1) || '/' || pg_temp.u(1) || '/p3.jpg', 'pending');
set local session_replication_role = origin;
select public.dm_photo_set_verdict(pg_temp.c(11), 'rejected', '{"adult":"VERY_LIKELY"}'::jsonb);
select public.dm_photo_set_verdict(pg_temp.c(12), 'rejected', null);
select public.dm_photo_set_verdict(pg_temp.c(13), 'clear', '{"adult":"UNLIKELY"}'::jsonb);
select pg_temp.chk((select snapshot ->> 'media_url' = pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg' and snapshot ->> 'conversation_id' = pg_temp.c(1)::text and (snapshot -> 'media') is not null and snapshot -> 'scores' is not null and reason = 'sexual_content' and status = 'pending' and reporter_id is null from public.reports where content_id = pg_temp.c(11)), '2: el reporte de SafeSearch guarda media_url (ruta exacta) además de conversation_id, media y scores');
select pg_temp.chk((select count(*) = 1 and bool_and(snapshot ->> 'media_url' is null and snapshot ->> 'cause' = 'invalid_media_source' and reason = 'other') from public.reports where content_id = pg_temp.c(12)), '2: el rechazo por origen no válido sigue como antes (sin media_url)');
select pg_temp.chk(not exists (select 1 from public.reports where content_id = pg_temp.c(13)), '2: un veredicto clear no crea reporte');
select pg_temp.chk((select media_moderation = 'rejected' from public.dm_messages where id = pg_temp.c(11)) and (select media_moderation = 'clear' from public.dm_messages where id = pg_temp.c(13)), '2: el veredicto se sigue guardando en el mensaje');
select public.dm_photo_set_verdict(pg_temp.c(11), 'rejected', '{"adult":"VERY_LIKELY"}'::jsonb);
select pg_temp.chk((select count(*) = 1 from public.reports where content_id = pg_temp.c(11)), '2: un segundo veredicto sobre el mismo mensaje no duplica el reporte');

-- ───────── 3. user_held_evidence: reportes con ruta, antiguos sin ruta y casos que no copian ─────────
-- (u1 subió p1.jpg y otro.jpg a la conversación 1; el reporte nuevo del paso 2 apunta a p1.jpg)
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg');
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(1) || '/otro.jpg');
select pg_temp.obj('dm-media', pg_temp.c(1) || '/' || pg_temp.u(2) || '/de-b.jpg');
select pg_temp.chk((select array_agg(src_path order by src_path) from public.user_held_evidence(pg_temp.u(1))) = array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg']::text[], '3: reporte nuevo (con ruta): se copia solo el archivo reportado');
-- antiguo: se le quita la ruta
set local session_replication_role = replica;
update public.reports set snapshot = snapshot - 'media_url' where content_id = pg_temp.c(11);
set local session_replication_role = origin;
select pg_temp.chk((select array_agg(src_path order by src_path) from public.user_held_evidence(pg_temp.u(1))) = array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/otro.jpg', pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg']::text[], '3: reporte antiguo (sin ruta): se copian los archivos de esa persona en esa conversación');
select pg_temp.chk(pg_temp.heldn(pg_temp.u(2)) = 0, '3: lo de la otra persona (no reportada) no se copia');
-- reporte de usuario de un mensaje de solo texto: sin marca 'media' → no arrastra la carpeta
set local session_replication_role = replica;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot)
  values (pg_temp.c(21), pg_temp.u(2), pg_temp.u(3), 'dm_message', pg_temp.c(22), 'harassment', 'pending', jsonb_build_object('body', 'hola', 'conversation_id', pg_temp.c(2)));
set local session_replication_role = origin;
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.c(2), pg_temp.u(3), pg_temp.u(2));
select pg_temp.obj('dm-media', pg_temp.c(2) || '/' || pg_temp.u(3) || '/foto-no-reportada.jpg');
select pg_temp.chk(pg_temp.heldn(pg_temp.u(3)) = 0, '3: un reporte de usuario de un mensaje de texto (sin ruta ni marca media) no copia las fotos de la persona');
-- ya copiado: no se repite
set local session_replication_role = replica;
update public.reports set evidence = jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', 'x', 'src_bucket', 'dm-media', 'src_path', pg_temp.c(1) || '/' || pg_temp.u(1) || '/otro.jpg', 'copied_at', now()),
                                                       jsonb_build_object('bucket', 'report-evidence', 'path', 'y', 'src_bucket', 'dm-media', 'src_path', pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg', 'copied_at', now()))
 where content_id = pg_temp.c(11);
set local session_replication_role = origin;
select pg_temp.chk(pg_temp.heldn(pg_temp.u(1)) = 0, '3: un archivo ya copiado a report-evidence no se vuelve a copiar');
set local session_replication_role = replica;
update public.reports set evidence = '[]'::jsonb where content_id = pg_temp.c(11);
-- resuelto ordinario (motivo other) y grave (sexual_content)
update public.reports set status = 'resolved', resolution = 'no_action', resolved_at = now() where content_id = pg_temp.c(11);
set local session_replication_role = origin;
select pg_temp.chk(pg_temp.heldn(pg_temp.u(1)) = 2, '3: reporte automático de sexual_content resuelto como no_action: sigue en hold un año (se copia)');
set local session_replication_role = replica;
update public.reports set reason = 'other' where content_id = pg_temp.c(11);
set local session_replication_role = origin;
select pg_temp.chk(pg_temp.heldn(pg_temp.u(1)) = 0, '3: el mismo reporte con motivo ordinario resuelto se libera (no se copia)');
set local session_replication_role = replica;
update public.reports set reason = 'sexual_content', status = 'pending', resolution = null, resolved_at = null where content_id = pg_temp.c(11);
set local session_replication_role = origin;

-- ───────── 4. chat_media_paths_in_use ─────────
select pg_temp.chk((select array_agg(x order by x) from public.chat_media_paths_in_use('dm-media', array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg', pg_temp.c(1) || '/' || pg_temp.u(2) || '/de-b.jpg', pg_temp.c(2) || '/' || pg_temp.u(3) || '/foto-no-reportada.jpg']) x)
  = array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg', pg_temp.c(1) || '/' || pg_temp.u(2) || '/de-b.jpg']::text[],
  '4: reporte antiguo sin ruta: retiene la carpeta de su conversación; el reporte de texto de otra conversación no retiene nada');
set local session_replication_role = replica;
update public.reports set snapshot = snapshot || jsonb_build_object('media_url', pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg') where content_id = pg_temp.c(11);
set local session_replication_role = origin;
select pg_temp.chk((select array_agg(x order by x) from public.chat_media_paths_in_use('dm-media', array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg', pg_temp.c(1) || '/' || pg_temp.u(1) || '/otro.jpg', pg_temp.c(1) || '/' || pg_temp.u(2) || '/de-b.jpg']) x)
  = array[pg_temp.c(1) || '/' || pg_temp.u(1) || '/p1.jpg']::text[], '4: reporte nuevo (con ruta): retiene SOLO su archivo, ya no el resto de la conversación');

-- ───────── 5. retention_purge: al caducar, el original de dm-media se encola ─────────
-- reporte nuevo caducado (conversación borrada, el archivo sigue en dm-media), reporte antiguo caducado (sin ruta, conversación borrada) y otro antiguo con la conversación viva
set local session_replication_role = replica;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, resolution, resolved_at, snapshot, evidence) values
  (pg_temp.c(31), null, pg_temp.u(4), 'dm_message', pg_temp.c(32), 'sexual_content', 'resolved', 'escalated_ncmec', now() - interval '731 days',
     jsonb_build_object('conversation_id', pg_temp.c(40), 'media', 'dm-media', 'media_url', pg_temp.c(40) || '/' || pg_temp.u(4) || '/nuevo.jpg'),
     jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', pg_temp.c(31) || '/dm-media/nuevo.jpg', 'src_bucket', 'dm-media', 'src_path', 'x', 'copied_at', now()))),
  (pg_temp.c(33), null, pg_temp.u(4), 'dm_message', pg_temp.c(34), 'sexual_content', 'resolved', 'no_action', now() - interval '731 days',
     jsonb_build_object('conversation_id', pg_temp.c(41), 'media', 'dm-media'), '[]'::jsonb),
  (pg_temp.c(35), null, pg_temp.u(4), 'dm_message', pg_temp.c(36), 'sexual_content', 'resolved', 'no_action', now() - interval '731 days',
     jsonb_build_object('conversation_id', pg_temp.c(2), 'media', 'dm-media'), '[]'::jsonb),
  (pg_temp.c(37), null, pg_temp.u(4), 'dm_message', pg_temp.c(38), 'sexual_content', 'resolved', 'no_action', now() - interval '100 days',
     jsonb_build_object('conversation_id', pg_temp.c(42), 'media', 'dm-media', 'media_url', pg_temp.c(42) || '/' || pg_temp.u(4) || '/reciente.jpg'), '[]'::jsonb);
set local session_replication_role = origin;
select pg_temp.obj('dm-media', pg_temp.c(40) || '/' || pg_temp.u(4) || '/nuevo.jpg');
select pg_temp.obj('dm-media', pg_temp.c(41) || '/' || pg_temp.u(4) || '/viejo1.jpg');
select pg_temp.obj('dm-media', pg_temp.c(41) || '/' || pg_temp.u(5) || '/viejo2.jpg');
select pg_temp.obj('dm-media', pg_temp.c(2) || '/' || pg_temp.u(3) || '/conv-viva.jpg');
select pg_temp.obj('dm-media', pg_temp.c(42) || '/' || pg_temp.u(4) || '/reciente.jpg');
select public.retention_purge();
select pg_temp.chk(not exists (select 1 from public.reports where id in (pg_temp.c(31), pg_temp.c(33), pg_temp.c(35))) and exists (select 1 from public.reports where id = pg_temp.c(37)), '5: caducan (730 días tras resolver, grave) y se borran los tres reportes viejos; el de 100 días se queda');
select pg_temp.chk(exists (select 1 from public.evidence_purge_queue where bucket = 'report-evidence' and path = pg_temp.c(31) || '/dm-media/nuevo.jpg'), '5: la copia de report-evidence se encola para borrarse (como antes)');
select pg_temp.chk(exists (select 1 from public.chat_media_purge_queue where bucket = 'dm-media' and path = pg_temp.c(40) || '/' || pg_temp.u(4) || '/nuevo.jpg'), '5: el original de dm-media de un reporte con ruta se encola (hallazgo 2 de E6e)');
select pg_temp.chk((select count(*) = 2 from public.chat_media_purge_queue where bucket = 'dm-media' and path like pg_temp.c(41) || '/%'), '5: un reporte antiguo sin ruta con la conversación borrada: se encola toda la carpeta de la conversación (2 archivos)');
select pg_temp.chk(not exists (select 1 from public.chat_media_purge_queue where path like pg_temp.c(2) || '/%'), '5: con la conversación viva no se encola nada de su carpeta');
select pg_temp.chk(not exists (select 1 from public.chat_media_purge_queue where path like pg_temp.c(42) || '/%'), '5: un reporte que no caduca no encola su archivo');
select pg_temp.chk((select array_agg(x) from public.chat_media_paths_in_use('dm-media', array[pg_temp.c(40) || '/' || pg_temp.u(4) || '/nuevo.jpg']) x) is null, '5: ya sin reporte en hold, chat-media-purge puede borrarlo (no está en uso)');

-- revisión independiente M1: dos reportes antiguos en hold de la misma conversación → cada uno lleva su copia
set local session_replication_role = replica;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(51), null, pg_temp.u(6), 'dm_message', pg_temp.c(52), 'sexual_content', 'pending', jsonb_build_object('conversation_id', pg_temp.c(50), 'media', 'dm-media')),
  (pg_temp.c(53), null, pg_temp.u(6), 'dm_message', pg_temp.c(54), 'sexual_content', 'pending', jsonb_build_object('conversation_id', pg_temp.c(50), 'media', 'dm-media'));
set local session_replication_role = origin;
select pg_temp.obj('dm-media', pg_temp.c(50) || '/' || pg_temp.u(6) || '/a.jpg');
select pg_temp.chk((select count(distinct report_id) = 2 from public.user_held_evidence(pg_temp.u(6))), '3: dos reportes antiguos en hold de la misma conversación: cada uno recibe su propia copia (revisión M1)');
-- revisión independiente M2: si no se puede encolar en dm-media, el purge de privacidad sigue adelante
set local session_replication_role = replica;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, resolution, resolved_at, snapshot) values
  (pg_temp.c(61), null, pg_temp.u(6), 'dm_message', pg_temp.c(62), 'sexual_content', 'resolved', 'no_action', now() - interval '800 days', jsonb_build_object('conversation_id', pg_temp.c(60), 'media', 'dm-media', 'media_url', pg_temp.c(60) || '/x/y.jpg'));
set local session_replication_role = origin;
alter table public.chat_media_purge_queue rename to chat_media_purge_queue_tmp;
select public.retention_purge();
alter table public.chat_media_purge_queue_tmp rename to chat_media_purge_queue;
select pg_temp.chk(not exists (select 1 from public.reports where id = pg_temp.c(61)), '5: con la cola de dm-media rota (tabla inexistente), retention_purge igualmente borra los reportes caducados (revisión M2)');

-- ───────── 6. rollback y reaplicar ─────────
SQL
cat "$R"
cat <<'SQL'
select pg_temp.chk(pg_get_functiondef('public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure) not like '%v_media%' and pg_get_functiondef('public.user_held_evidence(uuid)'::regprocedure) not like '%legacy%' and pg_get_functiondef('public.retention_purge()'::regprocedure) not like '%chat_media_purge_queue%' and pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) like '%dm_messages%' and pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) not like '%media%) is not null%', '6: el rollback deja las cuatro funciones como antes (279, 272, 304, 272)');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.chk(pg_get_functiondef('public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure) like '%v_media%' and pg_get_functiondef('public.user_held_evidence(uuid)'::regprocedure) like '%legacy%' and pg_get_functiondef('public.retention_purge()'::regprocedure) like '%chat_media_purge_queue%', '6: la 305 se aplica otra vez tras el rollback');
select 'MD5|' || p.proname || '|' || md5(p.prosrc) from pg_proc p where p.oid in ('public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure, 'public.user_held_evidence(uuid)'::regprocedure, 'public.chat_media_paths_in_use(text,text[])'::regprocedure, 'public.retention_purge()'::regprocedure) order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR|FATAL|psql:" | head -30
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 prosrc (tras reaplicar): /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
