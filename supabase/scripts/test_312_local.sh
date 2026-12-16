#!/usr/bin/env bash
# Prueba LOCAL de la migración 312 (archivo de otra cuenta: no se puede publicar y, si ya está publicado, se copia como evidencia). ROLLBACK.
#   bash supabase/scripts/test_312_local.sh        (con 306-310 aplicadas)
set -u
source "$(dirname "$0")/_sqltest.sh"
M="$ROOT/supabase/migrations/312_foreign_media_evidence.sql"
R="$ROOT/supabase/rollbacks/312_foreign_media_evidence_rollback.sql"
M310="$ROOT/supabase/migrations/310_evidence_orphan_sweep.sql"
TMP=$(mktemp)
{
sql_prelude
cat "$R" 2>/dev/null
cat <<'SQL'
select set_config('t.rel', md5(prosrc), true) from pg_proc where proname = 'evidence_release_adult_nudity';
select set_config('t.done', md5(prosrc), true) from pg_proc where proname = 'evidence_copy_done';
SQL
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat "$M310"   # reaplicar la 310 después no quita la protección (revisión independiente)
cat <<'SQL'
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3120000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.url(b text, p text) returns text language sql as $$ select 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/' || b || '/' || p $$;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pg_temp.u(n)::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
end $$;
grant execute on function pg_temp.u(int), pg_temp.url(text, text), pg_temp.login(int) to authenticated, service_role;
create function pg_temp.queue(c int) returns text language sql as $$
  select coalesce(string_agg(q.bucket || ':' || right(q.path, 8), ',' order by q.path), '-') from public.evidence_copy_queue q join public.reports r on r.id = q.report_id where r.content_id = pg_temp.u(c) $$;
create function pg_temp.report(who int, typ text, c int) returns void language plpgsql as $$
begin perform pg_temp.login(who); set local role authenticated; perform public.report_content(typ, pg_temp.u(c), 'child_safety', null); reset role; end $$;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u312' || n || '@example.com' from generate_series(1, 6) n;
insert into public.users (id, username) select pg_temp.u(n), 'u312_' || n from generate_series(1, 6) n on conflict (id) do nothing;
insert into storage.objects (bucket_id, name) values
  ('profile-media', pg_temp.u(1) || '/a-pm.jpg'), ('avatars', pg_temp.u(1) || '/a-av.jpg'), ('dm-media', 'conv/' || pg_temp.u(1) || '/a-dm.jpg'),
  ('profile-media', pg_temp.u(2) || '/b-own.jpg'), ('post-media', pg_temp.u(2) || '/business/x/b-biz.jpg'), ('avatars', pg_temp.u(2) || '/b-av.jpg'), ('covers', pg_temp.u(2) || '/b-cv.jpg');
-- datos anteriores a la regla: B (2) publica el archivo de A (1)
insert into public.posts (id, user_id, media_urls) values (pg_temp.u(100), pg_temp.u(2), array[pg_temp.url('profile-media', pg_temp.u(1) || '/a-pm.jpg'), pg_temp.url('profile-media', pg_temp.u(2) || '/b-own.jpg')]);
insert into public.posts (id, user_id, media_urls) values (pg_temp.u(101), pg_temp.u(2), array[pg_temp.url('dm-media', 'conv/' || pg_temp.u(1) || '/a-dm.jpg')]);
insert into public.stories (id, user_id, media_url, expires_at) values (pg_temp.u(102), pg_temp.u(2), pg_temp.url('profile-media', pg_temp.u(1) || '/a-pm.jpg'), now() + interval '1 day');
set local session_replication_role = origin;

-- ───── (2) al reportar se copia aunque sea de otra carpeta ─────
select pg_temp.report(3, 'post', 100);
select pg_temp.chk(pg_temp.queue(100) like '%a-pm.jpg%' and pg_temp.queue(100) like '%own.jpg%', 'publicación con archivo de otra cuenta: se copian el ajeno y el propio [' || pg_temp.queue(100) || ']');
select pg_temp.report(4, 'story', 102);
select pg_temp.chk(pg_temp.queue(102) like '%a-pm.jpg%', 'historia con archivo de otra cuenta: se copia [' || pg_temp.queue(102) || ']');
select pg_temp.report(3, 'post', 101);
select pg_temp.chk(pg_temp.queue(101) = '-', 'un archivo privado ajeno (dm-media) no se copia');

-- el original ajeno nunca se borra por un reporte sobre otra persona
set local session_replication_role = replica;
delete from public.posts where id = pg_temp.u(100);
delete from public.stories where id = pg_temp.u(102);
set local session_replication_role = origin;
create function pg_temp.done(c int, tail text) returns text language plpgsql as $$
declare q record;
begin
  select x.* into q from public.evidence_copy_queue x join public.reports r on r.id = x.report_id where r.content_id = pg_temp.u(c) and x.path like '%' || tail;
  if not found then return 'sin fila'; end if;
  return public.evidence_copy_done(q.id, jsonb_build_object('bucket', 'report-evidence', 'path', q.report_id || '/' || q.bucket || '/' || q.path, 'src_bucket', q.bucket, 'src_path', q.path))::text;
end $$;
select pg_temp.chk(pg_temp.done(102, 'a-pm.jpg') = 'false' and pg_temp.done(100, 'a-pm.jpg') = 'false', 'contenido borrado: el original de otra cuenta NO se borra');
select pg_temp.chk(pg_temp.done(100, 'own.jpg') = 'true', 'contenido borrado: el original propio sí');
select pg_temp.chk((select count(*) from public.reports r, jsonb_array_elements(r.evidence) e where r.content_id = pg_temp.u(100)) = 2, 'las dos copias quedan anotadas');
do $$ begin perform public.evidence_orphan_sweep(); end $$;
select pg_temp.chk(not exists (select 1 from private.orphan_file_checks where path like '%a-pm.jpg'), 'el barrido tampoco lo mira');
-- liberación de «desnudo adulto»: borra la copia, no el original ajeno
set local session_replication_role = replica;
update public.reports set status = 'resolved', reason = 'sexual_content', resolution = 'adult_nudity', resolved_at = now() - interval '8 days' where content_id = pg_temp.u(100);
insert into storage.objects (bucket_id, name) values ('post-media', pg_temp.u(1) || '/a-chat.jpg'), ('post-media', pg_temp.u(2) || '/b-chat.jpg');
insert into public.reports (reported_user_id, content_type, content_id, reason, status, resolution, resolved_at, evidence) values (pg_temp.u(2), 'post', pg_temp.u(103), 'sexual_content', 'resolved', 'adult_nudity', now() - interval '8 days',
  jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', 'k/1', 'src_bucket', 'post-media', 'src_path', pg_temp.u(1) || '/a-chat.jpg'),
                    jsonb_build_object('bucket', 'report-evidence', 'path', 'k/2', 'src_bucket', 'post-media', 'src_path', pg_temp.u(2) || '/b-chat.jpg')));
set local session_replication_role = origin;
do $$ begin perform public.evidence_release_adult_nudity(); end $$;
select pg_temp.chk(exists (select 1 from public.chat_media_purge_queue where path = pg_temp.u(2) || '/b-chat.jpg') and not exists (select 1 from public.chat_media_purge_queue where path = pg_temp.u(1) || '/a-chat.jpg'),
  'liberación a los 7 días: encola el original propio, no el ajeno');
select pg_temp.chk((select count(*) from public.evidence_purge_queue where path in ('k/1', 'k/2')) = 2, 'y las dos copias se borran');
-- si la cuenta dueña ya no existe, su archivo se libera como antes
set local session_replication_role = replica;
insert into storage.objects (bucket_id, name) values ('dm-media', 'conv/' || pg_temp.u(99) || '/gone.jpg');
insert into public.reports (reported_user_id, content_type, content_id, reason, status, resolution, resolved_at, evidence) values (null, 'dm_message', pg_temp.u(104), 'sexual_content', 'resolved', 'adult_nudity', now() - interval '8 days',
  jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', 'k/3', 'src_bucket', 'dm-media', 'src_path', 'conv/' || pg_temp.u(99) || '/gone.jpg')));
set local session_replication_role = origin;
do $$ begin perform public.evidence_release_adult_nudity(); end $$;
select pg_temp.chk(exists (select 1 from public.chat_media_purge_queue where path like '%gone.jpg'), 'cuenta dueña eliminada: su original se encola como antes');

-- ───── (1) al publicar solo archivos propios ─────
create function pg_temp.pub(n int, q text, want text, label text) returns void language plpgsql as $$
begin perform pg_temp.login(n); set local role authenticated; perform pg_temp.expect(q, want, label); reset role; end $$;
grant execute on function pg_temp.pub(int, text, text, text) to authenticated;
create function pg_temp.post(u text) returns text language sql as $$ select format('insert into public.posts (user_id, media_urls) values (%L, array[%L])', pg_temp.u(2), u) $$;
select pg_temp.pub(2, pg_temp.post(u), '23514 media_source_invalid', 'publicar rechaza: ' || label) from (values
  (pg_temp.url('profile-media', pg_temp.u(1) || '/a-pm.jpg'), 'archivo de otra cuenta'),
  ('https://evil.example.com/storage/v1/object/public/profile-media/' || pg_temp.u(2) || '/b.jpg', 'otro servidor'),
  ('https://evil.example.com/x.jpg', 'dirección externa'),
  (pg_temp.url('profile-media', pg_temp.u(2) || '/../' || pg_temp.u(1) || '/a-pm.jpg'), 'con «..»'),
  (pg_temp.url('profile-media', pg_temp.u(2) || '/%2e%2e/' || pg_temp.u(1) || '/a-pm.jpg'), 'con «..» codificado'),
  (pg_temp.url('profile-media', pg_temp.u(2) || '/b.jpg?x=1'), 'con consulta'),
  (pg_temp.url('profile-media', pg_temp.u(2) || '\b.jpg'), 'con barra invertida'),
  (pg_temp.url('dm-media', 'conv/' || pg_temp.u(2) || '/x.jpg'), 'bucket privado'),
  (pg_temp.u(2) || '/b-own.jpg', 'ruta suelta')) v(u, label);
select pg_temp.pub(2, pg_temp.post(pg_temp.url('profile-media', pg_temp.u(2) || '/1700000000000-ab12cd34.jpg')), 'ok', 'publicación propia (app)');
select pg_temp.pub(2, pg_temp.post('http://127.0.0.1:54321/storage/v1/object/public/profile-media/' || pg_temp.u(2) || '/l.jpg'), 'ok', 'publicación propia en la pila local');
select pg_temp.pub(2, format('insert into public.posts (user_id, caption) values (%L, ''solo texto'')', pg_temp.u(2)), 'ok', 'publicación sin fotos');
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, status) values (pg_temp.u(900), pg_temp.u(2), 'b312', 'b312-test', 'verified');
set local session_replication_role = origin;
select pg_temp.pub(2, format('insert into public.posts (user_id, business_id, media_urls) values (%L, %L, array[%L])', pg_temp.u(2), pg_temp.u(900), pg_temp.url('post-media', pg_temp.u(2) || '/business/' || pg_temp.u(900) || '/f81d4fae.webp')), 'ok', 'publicación de local (web, ruta del personal)');
select pg_temp.pub(2, format('insert into public.stories (user_id, media_url, expires_at) values (%L, %L, now())', pg_temp.u(2), pg_temp.url('story-media', pg_temp.u(1) || '/s.jpg')), '23514 media_source_invalid', 'historia con archivo ajeno');
select pg_temp.pub(2, format('insert into public.stories (user_id, media_url, expires_at) values (%L, %L, now())', pg_temp.u(2), pg_temp.url('story-media', pg_temp.u(2) || '/s.jpg')), 'ok', 'historia propia');
select pg_temp.pub(2, format('update public.users set avatar_url = %L where id = %L', pg_temp.url('avatars', pg_temp.u(1) || '/a-av.jpg'), pg_temp.u(2)), '23514 media_source_invalid', 'avatar de otra cuenta');
select pg_temp.pub(2, format('update public.users set cover_url = %L where id = %L', 'https://evil.example.com/c.jpg', pg_temp.u(2)), '23514 media_source_invalid', 'portada externa');
select pg_temp.pub(2, format('update public.users set avatar_url = %L, cover_url = %L where id = %L', pg_temp.url('avatars', pg_temp.u(2) || '/1700.jpg'), pg_temp.url('covers', pg_temp.u(2) || '/1700.jpg'), pg_temp.u(2)), 'ok', 'avatar y portada propios');
select pg_temp.pub(2, format('update public.users set avatar_url = null where id = %L', pg_temp.u(2)), 'ok', 'quitar el avatar');
-- valores antiguos que no cumplen la regla: guardar el perfil sin cambiarlos sigue funcionando
set local session_replication_role = replica;
update public.users set avatar_url = 'https://old.example.com/me.jpg' where id = pg_temp.u(5);
set local session_replication_role = origin;
select pg_temp.pub(5, format('update public.users set avatar_url = %L, bio = ''hola'' where id = %L', 'https://old.example.com/me.jpg', pg_temp.u(5)), 'ok', 'perfil con avatar antiguo: se puede guardar sin cambiarlo');
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true), set_config('request.jwt.claim.role', '', true);
select pg_temp.expect(format('update public.users set avatar_url = ''https://seed.example.com/x.jpg'' where id = %L', pg_temp.u(6)), 'ok', 'postgres (semillas) sin la regla');
select 'MD5|' || p.oid::regprocedure || ' ' || md5(p.prosrc) from pg_proc p where p.proname in ('report_evidence_files', 'evidence_copy_done', 'evidence_release_adult_nudity', 'publish_media_source_guard', 'media_url_is_own', 'may_delete_original') order by 1;
SQL
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
cat <<'SQL'
select pg_temp.chk((select md5(prosrc) from pg_proc where proname = 'report_evidence_files') = '88a3217c429979b07c4ad53d4d65b06c'
  and (select md5(prosrc) from pg_proc where proname = 'evidence_copy_done') = current_setting('t.done')
  and (select md5(prosrc) from pg_proc where proname = 'evidence_release_adult_nudity') = current_setting('t.rel')
  and not exists (select 1 from pg_trigger where tgname = 'trg_publish_media_source_guard'), 'el rollback deja las tres funciones como estaban y sin disparadores');
SQL
cat "$M" 2>/dev/null
echo "select pg_temp.chk((select count(*) from pg_trigger where tgname = 'trg_publish_media_source_guard') = 3, 'la 312 se vuelve a aplicar: 3 disparadores');"
echo "rollback;"
} > "$TMP"
run_sql "$TMP"; s=$?; rm -f "$TMP"; exit $s
