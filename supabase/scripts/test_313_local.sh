#!/usr/bin/env bash
# Prueba LOCAL de la migración 313 (reporte sin persona reportada: nunca borra el archivo de una cuenta viva). ROLLBACK.
#   bash supabase/scripts/test_313_local.sh        (con 306-312 aplicadas)
set -u
source "$(dirname "$0")/_sqltest.sh"
M="$ROOT/supabase/migrations/313_may_delete_original_null.sql"
R="$ROOT/supabase/rollbacks/313_may_delete_original_null_rollback.sql"
TMP=$(mktemp)
{
sql_prelude
cat "$R" 2>/dev/null
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3130000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u313' || n || '@example.com' from generate_series(1, 2) n;
insert into public.users (id, username) select pg_temp.u(n), 'u313_' || n from generate_series(1, 2) n on conflict (id) do nothing;
-- 1 y 2 viven; 99 ya no existe
insert into storage.objects (bucket_id, name) values ('profile-media', pg_temp.u(1) || '/live.jpg'), ('profile-media', pg_temp.u(99) || '/gone.jpg'),
  ('dm-media', 'conv/' || pg_temp.u(1) || '/live-dm.jpg'), ('voice-notes', 'room/r/' || pg_temp.u(1) || '/live-v.m4a'), ('post-media', pg_temp.u(1) || '/live-chat.jpg'), ('post-media', pg_temp.u(99) || '/gone-chat.jpg');
set local session_replication_role = origin;

select pg_temp.chk(private.may_delete_original(null, b, p) is false, 'sin persona reportada, archivo de una cuenta viva: NO (' || b || ')') from (values
  ('profile-media', pg_temp.u(1) || '/live.jpg'), ('dm-media', 'conv/' || pg_temp.u(1) || '/live-dm.jpg'), ('voice-notes', 'room/r/' || pg_temp.u(1) || '/live-v.m4a')) v(b, p);
select pg_temp.chk(private.may_delete_original(null, 'profile-media', pg_temp.u(99) || '/gone.jpg') is true, 'sin persona reportada, la cuenta dueña ya no existe: sí');
select pg_temp.chk(private.may_delete_original(pg_temp.u(1), 'profile-media', pg_temp.u(1) || '/live.jpg') is true, 'archivo de la persona reportada: sí');
select pg_temp.chk(private.may_delete_original(pg_temp.u(2), 'profile-media', pg_temp.u(1) || '/live.jpg') is false, 'archivo de otra cuenta viva: no');
select pg_temp.chk(private.may_delete_original(null, null, null) is not null, 'nunca devuelve NULL');

-- evidence_copy_done: reporte de una cuenta eliminada sobre contenido ya borrado
create function pg_temp.done(c int, b text, p text) returns boolean language plpgsql as $$
declare v_r uuid; q uuid;
begin
  insert into public.reports (reported_user_id, content_type, content_id, reason, status) values (null, 'post', pg_temp.u(c), 'child_safety', 'pending') returning id into v_r;
  insert into public.evidence_copy_queue (report_id, bucket, path) values (v_r, b, p) returning id into q;
  return public.evidence_copy_done(q, jsonb_build_object('bucket', 'report-evidence', 'path', v_r || '/' || b || '/' || p, 'src_bucket', b, 'src_path', p));
end $$;
select pg_temp.chk(pg_temp.done(100, 'profile-media', pg_temp.u(1) || '/live.jpg') is false, 'copia hecha: el original de una cuenta viva no se borra');
select pg_temp.chk(pg_temp.done(101, 'profile-media', pg_temp.u(99) || '/gone.jpg') is true, 'copia hecha: el original de la cuenta eliminada sí, como hasta ahora');

-- liberación a los 7 días (ahí va en un where)
set local session_replication_role = replica;
insert into public.reports (reported_user_id, content_type, content_id, reason, status, resolution, resolved_at, evidence) values (null, 'post', pg_temp.u(102), 'sexual_content', 'resolved', 'adult_nudity', now() - interval '8 days',
  jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', 'k/1', 'src_bucket', 'post-media', 'src_path', pg_temp.u(1) || '/live-chat.jpg'),
                    jsonb_build_object('bucket', 'report-evidence', 'path', 'k/2', 'src_bucket', 'post-media', 'src_path', pg_temp.u(99) || '/gone-chat.jpg')));
set local session_replication_role = origin;
do $$ begin perform public.evidence_release_adult_nudity(); end $$;
select pg_temp.chk(not exists (select 1 from public.chat_media_purge_queue where path like '%/live-chat.jpg') and exists (select 1 from public.chat_media_purge_queue where path like '%/gone-chat.jpg'),
  'liberación: encola el original de la cuenta eliminada, no el de la viva');
select 'MD5|' || p.oid::regprocedure || ' ' || md5(p.prosrc) from pg_proc p where p.proname = 'may_delete_original';
SQL
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
echo "select pg_temp.chk((select md5(prosrc) from pg_proc where proname = 'may_delete_original') = '8232f0009fbca315fea02da71365c12c', 'el rollback deja la función de la 310');"
cat "$M" 2>/dev/null
echo "select pg_temp.chk(private.may_delete_original(null, 'profile-media', pg_temp.u(1) || '/live.jpg') is false, 'la 313 se vuelve a aplicar');"
echo "rollback;"
} > "$TMP"
run_sql "$TMP"; s=$?; rm -f "$TMP"; exit $s
