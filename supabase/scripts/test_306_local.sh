#!/usr/bin/env bash
# Prueba LOCAL de la migración 306 (la evidencia se copia al reportar). TODO dentro de UNA transacción que termina en ROLLBACK: aplica la 306 dos veces
# (idempotente), prueba, aplica su rollback y la vuelve a aplicar. Solo contra el contenedor local; parte de una base local con 245…305 aplicadas.
#   bash supabase/scripts/test_306_local.sh
# La prueba de punta a punta (funciones reales, Storage real, políticas de borrado) es supabase/scripts/test_306_e2e_local.mjs.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/306_evidence_copy_on_report.sql"
R="$ROOT/supabase/rollbacks/306_evidence_copy_on_report_rollback.sql"

TMP=$(mktemp)
{
echo '\set ON_ERROR_STOP on'
echo 'begin;'
cat "$M"
cat "$M"
# AFTER_SQL=<archivo>: migración posterior que se carga encima (p. ej. la 309) para correr estos mismos casos con ella
[ -n "${AFTER_SQL:-}" ] && cat "$AFTER_SQL"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3060000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3060000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.obj(b text, p text) returns void language sql as $$ insert into storage.objects (bucket_id, name) values (b, p) $$;
create function pg_temp.q(r uuid) returns int language sql as $$ select count(*)::int from public.evidence_copy_queue where report_id = r $$;
create function pg_temp.used(b text, p text) returns boolean language sql as $$ select exists (select 1 from public.chat_media_paths_in_use(b, array[p])) $$;
create function pg_temp.entry(b text, p text) returns jsonb language sql as $$ select jsonb_build_object('bucket', 'report-evidence', 'path', 'r/' || b || '/' || p, 'src_bucket', b, 'src_path', p) $$;

insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u306' || n || '@example.com' from generate_series(1, 5) n;
insert into public.users (id, username) select pg_temp.u(n), 'u306_' || n from generate_series(1, 5) n on conflict (id) do nothing;

-- ───────── 1. permisos ─────────
select pg_temp.chk(not has_table_privilege('authenticated', 'public.evidence_copy_queue', 'select') and not has_table_privilege('anon', 'public.evidence_copy_queue', 'select') and has_table_privilege('service_role', 'public.evidence_copy_queue', 'select'), '1: la cola solo la ve service_role');
select pg_temp.chk((select relrowsecurity from pg_class where oid = 'public.evidence_copy_queue'::regclass), '1: RLS activada en la cola');
select pg_temp.chk(not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and has_function_privilege('service_role', f, 'execute'), '1: solo service_role ejecuta ' || f)
  from unnest(array['public.report_evidence_files(uuid)', 'public.evidence_copy_done(uuid,jsonb)', 'public.evidence_copy_retry()', 'public.user_held_evidence(uuid)', 'public.chat_media_paths_in_use(text,text[])']) f;
select pg_temp.chk(not has_function_privilege('anon', 'private.evidence_pending(text,text)', 'execute'), '1: anon no ejecuta private.evidence_pending');
select pg_temp.chk((select count(*) = 2 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname in ('evidence pending delete', 'evidence pending update') and permissive = 'RESTRICTIVE'), '1: dos políticas RESTRICTIVAS (delete y update)');
select pg_temp.chk((select count(*) = 1 from cron.job where jobname = 'evidence-copy-retry' and schedule = '*/5 * * * *'), '1: cron cada 5 minutos, una sola vez');
select pg_temp.chk(public.evidence_copy_retry() = 0, '1: sin secreto en la bóveda el reintento no hace nada (local)');

-- ───────── 2. al crear un reporte se apuntan sus archivos ─────────
select pg_temp.obj('profile-media', pg_temp.u(1) || '/p.jpg');
select pg_temp.obj('profile-media', pg_temp.u(1) || '/q.jpg');
select pg_temp.obj('profile-media', pg_temp.u(2) || '/de-otro.jpg');
set local session_replication_role = replica;
insert into public.posts (id, user_id, media_urls) values (pg_temp.c(1), pg_temp.u(1), array['https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/p.jpg']);
set local session_replication_role = origin;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(11), pg_temp.u(3), pg_temp.u(1), 'post', pg_temp.c(1), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array('https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/p.jpg', 'https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(2) || '/de-otro.jpg'))),
  (pg_temp.c(12), pg_temp.u(3), pg_temp.u(1), 'comment', pg_temp.c(2), 'spam', 'pending', jsonb_build_object('body', 'hola')),
  (pg_temp.c(13), pg_temp.u(3), pg_temp.u(1), 'user', null, 'spam', 'pending', null);
select pg_temp.chk(pg_temp.q(pg_temp.c(11)) = 1 and exists (select 1 from public.evidence_copy_queue where report_id = pg_temp.c(11) and bucket = 'profile-media' and path = pg_temp.u(1) || '/p.jpg'), '2: el reporte apunta SOLO el archivo que nombra y es de la persona (no el ajeno ni el no reportado)');
select pg_temp.chk(pg_temp.q(pg_temp.c(12)) = 0 and pg_temp.q(pg_temp.c(13)) = 0, '2: sin archivos (texto, o sin snapshot) no se apunta nada');

-- ───────── 3. chat_media_paths_in_use: pendiente retiene; copiado libera ─────────
select pg_temp.chk(pg_temp.used('profile-media', pg_temp.u(1) || '/p.jpg'), '3: pendiente de copiar = en uso');
select pg_temp.chk(public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(11)), pg_temp.entry('profile-media', pg_temp.u(1) || '/p.jpg')) = false, '3: con la publicación viva el original NO sobra');
select pg_temp.chk(pg_temp.q(pg_temp.c(11)) = 0 and (select jsonb_array_length(evidence) = 1 and evidence_copied_at is not null from public.reports where id = pg_temp.c(11)), '3: la copia queda anotada y sale de la cola');
select pg_temp.chk(pg_temp.used('post-media', pg_temp.u(1) || '/no-existe') = false, '3: lo que nadie nombra no está en uso');

-- ───────── 4. evidence_copy_done: cuándo sobra el original ─────────
set local session_replication_role = replica;
delete from public.posts where id = pg_temp.c(1);
set local session_replication_role = origin;
insert into public.evidence_copy_queue (report_id, bucket, path) values (pg_temp.c(11), 'profile-media', pg_temp.u(1) || '/p.jpg');
select pg_temp.chk(public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(11)), null), '4: publicación borrada y sin referencias: el original sobra');
select pg_temp.chk((select jsonb_array_length(evidence) = 1 from public.reports where id = pg_temp.c(11)), '4: llamar otra vez no duplica la anotación');
insert into public.evidence_copy_queue (report_id, bucket, path) values (pg_temp.c(11), 'profile-media', pg_temp.u(1) || '/q.jpg');
select pg_temp.chk(public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(11)), null) = false, '4: sin copia anotada, nunca sobra');
set local session_replication_role = replica;
insert into public.posts (id, user_id, media_urls) values (pg_temp.c(3), pg_temp.u(1), array['https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/p.jpg']);
set local session_replication_role = origin;
insert into public.evidence_copy_queue (report_id, bucket, path) values (pg_temp.c(11), 'profile-media', pg_temp.u(1) || '/p.jpg');
select pg_temp.chk(public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(11)), null) = false, '4: si otra publicación lo usa, no sobra');
select pg_temp.obj('avatars', pg_temp.u(4) || '/1.jpg');
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(14), pg_temp.u(3), pg_temp.u(4), 'user', null, 'spam', 'pending', jsonb_build_object('avatar_url', 'https://x.supabase.co/storage/v1/object/public/avatars/' || pg_temp.u(4) || '/1.jpg'));
select pg_temp.chk(pg_temp.q(pg_temp.c(14)) = 1 and public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(14)), pg_temp.entry('avatars', pg_temp.u(4) || '/1.jpg')) = false, '4: un avatar nunca se limpia');
select pg_temp.chk(public.evidence_copy_done(pg_temp.c(99), null) = false, '4: una fila que no existe no hace nada');

-- ───────── 5. purga de 24 h: un mensaje reportado no se pierde ni su archivo se borra ─────────
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug) values (pg_temp.c(20), pg_temp.u(3), 'u306', 'u306-slug');
insert into public.rooms (id, business_id, name) values (pg_temp.c(21), pg_temp.c(20), 'u306');
insert into public.messages (id, room_id, user_id, body, type, media_url, created_at) values (pg_temp.c(22), pg_temp.c(21), pg_temp.u(2), '', 'photo', 'https://x.supabase.co/storage/v1/object/public/post-media/' || pg_temp.u(2) || '/chat.jpg', now() - interval '30 hours');
set local session_replication_role = origin;
select pg_temp.obj('post-media', pg_temp.u(2) || '/chat.jpg');
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(23), pg_temp.u(3), pg_temp.u(2), 'message', pg_temp.c(22), 'spam', 'pending', jsonb_build_object('media_url', 'https://x.supabase.co/storage/v1/object/public/post-media/' || pg_temp.u(2) || '/chat.jpg'));
select public.purge_expired_messages();
select pg_temp.chk(exists (select 1 from public.messages where id = pg_temp.c(22)) and not exists (select 1 from public.chat_media_purge_queue where path = pg_temp.u(2) || '/chat.jpg'), '5: a las 24 h el mensaje reportado y su foto se conservan (ya lo hacía la 278)');

-- ───────── 6. el reporte nunca falla, ni se vuelve lento ─────────
alter table public.evidence_copy_queue rename to evidence_copy_queue_tmp;
insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
  (pg_temp.c(31), pg_temp.u(3), pg_temp.u(1), 'post', pg_temp.c(3), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array('https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(1) || '/p.jpg')));
alter table public.evidence_copy_queue_tmp rename to evidence_copy_queue;
select pg_temp.chk(exists (select 1 from public.reports where id = pg_temp.c(31)), '6: con la cola rota (tabla inexistente) el reporte se crea igual');
-- 200 archivos de la persona y 20 reportes suyos en hold: peor caso realista
insert into storage.objects (bucket_id, name) select 'profile-media', pg_temp.u(5) || '/f' || g || '.jpg' from generate_series(1, 200) g;
do $$
declare t0 timestamptz; with_ms numeric; without_ms numeric; i int;
begin
  t0 := clock_timestamp();
  for i in 1..20 loop
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
      (pg_temp.u(3), pg_temp.u(5), 'post', gen_random_uuid(), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array('https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(5) || '/f' || i || '.jpg')));
  end loop;
  with_ms := extract(epoch from clock_timestamp() - t0) * 1000 / 20;
  alter table public.reports disable trigger trg_reports_enqueue_evidence;
  t0 := clock_timestamp();
  for i in 21..40 loop
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot) values
      (pg_temp.u(3), pg_temp.u(5), 'post', gen_random_uuid(), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array('https://x.supabase.co/storage/v1/object/public/profile-media/' || pg_temp.u(5) || '/f' || i || '.jpg')));
  end loop;
  without_ms := extract(epoch from clock_timestamp() - t0) * 1000 / 20;
  alter table public.reports enable trigger trg_reports_enqueue_evidence;
  raise notice 'MEDIDA|reporte con trigger % ms, sin trigger % ms', round(with_ms, 2), round(without_ms, 2);
  insert into t_out values (with_ms < 15, '6: crear un reporte cuesta poco (con 200 archivos y 20 reportes de la persona)');
  t0 := clock_timestamp();
  perform count(*) from (select private.evidence_pending('profile-media', 'nada/' || g) from generate_series(1, 10000) g) s;
  raise notice 'MEDIDA|politica de borrado: % ms por objeto', round((extract(epoch from clock_timestamp() - t0) * 1000 / 10000)::numeric, 4);
end $$;

-- ───────── 7. foto de Match: el reporte lo crea la base ─────────
select pg_temp.obj('match-photos', pg_temp.u(1) || '/m.webp');
set local session_replication_role = replica;
insert into public.match_photos (id, user_id, path, status) values (pg_temp.c(41), pg_temp.u(1), pg_temp.u(1) || '/m.webp', 'pending'), (pg_temp.c(42), pg_temp.u(1), pg_temp.u(1) || '/v.webp', 'pending');
set local session_replication_role = origin;
update public.match_photos set status = 'rejected', rejection_reason = 'auto_violence' where id = pg_temp.c(42);
update public.match_photos set status = 'rejected', rejection_reason = 'auto_explicit' where id = pg_temp.c(41);
update public.match_photos set status = 'rejected' where id = pg_temp.c(41);
select pg_temp.chk((select count(*) = 1 from public.reports where content_type = 'match_photo' and content_id = pg_temp.c(41) and priority = 'urgent') and not exists (select 1 from public.reports where content_id = pg_temp.c(42)), '7: explícita → un solo reporte urgente; violencia → ninguno');
select pg_temp.chk((select count(*) = 1 from public.evidence_copy_queue where bucket = 'match-photos' and path = pg_temp.u(1) || '/m.webp'), '7: su foto queda pendiente de copiar');
select pg_temp.chk(exists (select 1 from public.user_held_evidence(pg_temp.u(1)) where src_bucket = 'match-photos'), '7: delete-account la recibe (paso 3a)');
select pg_temp.chk(public.evidence_copy_done((select id from public.evidence_copy_queue where bucket = 'match-photos' and path = pg_temp.u(1) || '/m.webp'), pg_temp.entry('match-photos', pg_temp.u(1) || '/m.webp')), '7: copiada, el original de match-photos sobra');

-- la selección por reporte coincide con la de delete-account (user_held_evidence) para los reportes con archivos pendientes
select pg_temp.chk(not exists (
   (select h.report_id, h.src_bucket, h.src_path from public.user_held_evidence(pg_temp.u(5)) h except select r.id, f.bucket, f.path from public.reports r cross join lateral public.report_evidence_files(r.id) f where r.reported_user_id = pg_temp.u(5))
   union all (select r.id, f.bucket, f.path from public.reports r cross join lateral public.report_evidence_files(r.id) f where r.reported_user_id = pg_temp.u(5) except select h.report_id, h.src_bucket, h.src_path from public.user_held_evidence(pg_temp.u(5)) h))
  and (select count(*) from public.user_held_evidence(pg_temp.u(5))) > 0, '6: la selección por reporte coincide con la de delete-account');

-- ───────── 9. rutas disfrazadas, fallo del reporte automático, copias atascadas ─────────
select pg_temp.chk(private.storage_url_text('https://h/storage/v1/object/public/profile-media/u/q/%2e%2e//%79.jpg?x=1') = 'https:/h/storage/v1/object/public/profile-media/u/y.jpg', '9: decodifica y resuelve . .. //');
select pg_temp.chk(private.storage_url_text('a/100%.jpg') = 'a/100%.jpg' and private.storage_url_text('a/%ff.jpg') = 'a/%ff.jpg', '9: codificación rota se deja como está');
alter table public.reports rename to reports_tmp;
set local session_replication_role = replica;
insert into public.match_photos (id, user_id, path, status) values (pg_temp.c(43), pg_temp.u(2), pg_temp.u(2) || '/w.webp', 'pending');
set local session_replication_role = origin;
do $$ begin
  update public.match_photos set status = 'rejected', rejection_reason = 'auto_explicit' where id = pg_temp.c(43);
  insert into t_out values (false, '9: sin reporte no hay rechazo (se reintenta)');
exception when others then
  insert into t_out values ((select status = 'pending' from public.match_photos where id = pg_temp.c(43)), '9: sin reporte no hay rechazo (se reintenta)');
end $$;
alter table public.reports_tmp rename to reports;
delete from public.evidence_copy_queue where report_id = pg_temp.c(23);
select public.evidence_copy_retry();
select pg_temp.chk(pg_temp.q(pg_temp.c(23)) = 1, '9: el cron recupera un reporte reciente que se quedó sin encolar');
update public.evidence_copy_queue set attempts = 6 where report_id = pg_temp.c(23);
select public.evidence_copy_retry();
select public.evidence_copy_retry();
select pg_temp.chk((select count(*) = 1 from public.security_logs l join public.evidence_copy_queue q on q.id = l.target_id where l.action = 'evidence_copy_failing' and q.report_id = pg_temp.c(23)), '9: copia atascada: un solo aviso en security_logs y la fila sigue');

-- formas que el navegador muestra igual (cada una sobre el mismo objeto {uid}/y.jpg)
select pg_temp.obj('profile-media', pg_temp.u(2) || '/y.jpg');
set local session_replication_role = replica;
create temp table t_urls (k text, url text) on commit drop;
insert into t_urls
  with b as (select 'https://h/storage/v1/object/public/profile-media/' as p, pg_temp.u(2)::text as u)
  select 'barra invertida', p || replace('X', 'X', 'x') from b where false
  union all select 'barra invertida', 'https://h/storage/v1/object/public/profile-media' || chr(92) || u || chr(92) || 'y.jpg' from b
  union all select 'tabulador dentro', p || u || '/y' || chr(9) || '.jpg' from b
  union all select 'espacio final', p || u || '/y.jpg ' from b
  union all select 'byte invalido antes de ..', p || u || '/%FF/../%79.jpg' from b
  union all select 'byte cero antes de ..', p || u || '/%00/../%79.jpg' from b
  union all select 'esquema con barras invertidas', 'https:' || chr(92) || chr(92) || 'h/storage/v1/object/public/profile-media/' || u || '/y.jpg' from b
  union all select 'tabulador en el esquema', 'ht' || chr(9) || 'tps://h/storage/v1/object/public/profile-media/' || u || '/y.jpg' from b
  union all select 'control al principio', chr(1) || p || u || '/y.jpg' from b;
set local session_replication_role = origin;
do $$
declare x record; rid uuid;
begin
  for x in select * from t_urls loop
    rid := gen_random_uuid();
    insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot)
      values (rid, pg_temp.u(3), pg_temp.u(2), 'post', gen_random_uuid(), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array(x.url)));
    insert into t_out values (exists (select 1 from public.evidence_copy_queue where report_id = rid and path = pg_temp.u(2) || '/y.jpg'), '9: se encola con ' || x.k);
  end loop;
end $$;
select pg_temp.chk((select count(*) = 8 from t_urls), '9: se probaron las 8 formas');

-- ───────── 8. rollback y reaplicar ─────────
delete from public.evidence_copy_queue;
SQL
cat "$R"
cat <<'SQL'
select pg_temp.chk(to_regclass('public.evidence_copy_queue') is null and to_regprocedure('public.evidence_copy_done(uuid,jsonb)') is null and not exists (select 1 from pg_policies where policyname like 'evidence pending%') and not exists (select 1 from cron.job where jobname = 'evidence-copy-retry') and pg_get_functiondef('public.user_held_evidence(uuid)'::regprocedure) not like '%match_photo%' and pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) not like '%evidence_copy_queue%', '8: el rollback lo deja como la 305');
SQL
cat "$M"
cat <<'SQL'
select pg_temp.chk(to_regclass('public.evidence_copy_queue') is not null and exists (select 1 from cron.job where jobname = 'evidence-copy-retry'), '8: la 306 se aplica otra vez tras el rollback');
select 'MD5|' || p.oid::regprocedure || '|' || md5(p.prosrc) from pg_proc p where p.proname in ('report_evidence_files', 'user_held_evidence', 'chat_media_paths_in_use', 'reports_enqueue_evidence', 'evidence_pending', 'evidence_copy_done', 'evidence_copy_retry', 'match_photo_auto_report', 'storage_url_text') order by 1;
select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
echo "$OUT" | grep -E -A3 "ERROR|FATAL" | head -30
echo "$OUT" | grep -o 'MEDIDA|.*' | sed -e 's/^MEDIDA|/  medida: /'
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|/  md5 prosrc (tras reaplicar): /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
