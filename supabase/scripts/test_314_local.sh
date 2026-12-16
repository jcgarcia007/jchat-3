#!/usr/bin/env bash
# Prueba LOCAL de la migración 314 (al reportar un perfil, la portada entra en el snapshot y se copia como evidencia). ROLLBACK.
#   bash supabase/scripts/test_314_local.sh        (con 306-313 aplicadas)
set -u
source "$(dirname "$0")/_sqltest.sh"
M="$ROOT/supabase/migrations/314_report_profile_cover.sql"
R="$ROOT/supabase/rollbacks/314_report_profile_cover_rollback.sql"
TMP=$(mktemp)
{
sql_prelude
cat "$R" 2>/dev/null
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3140000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.url(b text, p text) returns text language sql as $$ select 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/' || b || '/' || p $$;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pg_temp.u(n)::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
end $$;
grant execute on function pg_temp.u(int), pg_temp.login(int) to authenticated;
create function pg_temp.report(who int, target int) returns uuid language plpgsql as $$
declare v uuid;
begin perform pg_temp.login(who); set local role authenticated; v := public.report_content('user', pg_temp.u(target), 'child_safety', null); reset role; return v; end $$;
create function pg_temp.queue(r uuid) returns text language sql as $$
  select coalesce(string_agg(bucket || ':' || split_part(path, '/', 2), ',' order by bucket, path), '-') from public.evidence_copy_queue where report_id = r $$;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u314' || n || '@example.com' from generate_series(1, 9) n;
insert into public.users (id, username) select pg_temp.u(n), 'u314_' || n from generate_series(1, 9) n on conflict (id) do nothing;
insert into storage.objects (bucket_id, name) values
  ('avatars', pg_temp.u(1) || '/av.jpg'), ('covers', pg_temp.u(1) || '/cv.jpg'), ('covers', pg_temp.u(2) || '/bare.jpg'), ('covers', pg_temp.u(9) || '/foreign.jpg'),
  ('dm-media', 'conv/' || pg_temp.u(9) || '/private.jpg'), ('covers', pg_temp.u(5) || '/only.jpg');
update public.users set avatar_url = pg_temp.url('avatars', pg_temp.u(1) || '/av.jpg'), cover_url = pg_temp.url('covers', pg_temp.u(1) || '/cv.jpg') where id = pg_temp.u(1);
update public.users set cover_url = pg_temp.u(2) || '/bare.jpg' where id = pg_temp.u(2);                       -- valor antiguo sin URL
update public.users set cover_url = pg_temp.url('covers', pg_temp.u(9) || '/foreign.jpg') where id = pg_temp.u(3);   -- archivo de otra cuenta, público
update public.users set cover_url = pg_temp.url('dm-media', 'conv/' || pg_temp.u(9) || '/private.jpg') where id = pg_temp.u(4);  -- ajeno y privado
update public.users set cover_url = pg_temp.url('covers', pg_temp.u(5) || '/only.jpg') where id = pg_temp.u(5);
set local session_replication_role = origin;

create temp table r as select 1 as n, pg_temp.report(6, 1) as id;
select pg_temp.chk((select snapshot ->> 'cover_url' from public.reports where id = r.id) = pg_temp.url('covers', pg_temp.u(1) || '/cv.jpg'), 'el snapshot del perfil guarda la portada') from r;
select pg_temp.chk(pg_temp.queue(id) = 'avatars:av.jpg,covers:cv.jpg', 'se copian avatar y portada [' || pg_temp.queue(id) || ']') from r;
select pg_temp.chk(pg_temp.queue(pg_temp.report(6, 2)) = 'covers:bare.jpg', 'portada antigua guardada como ruta suelta: bucket covers');
select pg_temp.chk(pg_temp.queue(pg_temp.report(6, 3)) = 'covers:foreign.jpg', 'portada que es un archivo público de otra cuenta: se copia');
select pg_temp.chk(pg_temp.queue(pg_temp.report(6, 4)) = '-', 'archivo privado ajeno puesto de portada: no se copia');
select pg_temp.chk(pg_temp.queue(pg_temp.report(7, 5)) = 'covers:only.jpg', 'perfil solo con portada');
select pg_temp.chk(exists (select 1 from public.user_held_evidence(pg_temp.u(1)) where src_bucket = 'covers'), 'delete-account ve la portada (user_held_evidence)');
select pg_temp.chk(private.evidence_pending('covers', pg_temp.u(1) || '/cv.jpg'), 'copia pendiente: el original está protegido');
select pg_temp.chk(exists (select 1 from public.chat_media_paths_in_use('covers', array[pg_temp.u(1) || '/cv.jpg'])), 'y cuenta como en uso');

-- la persona no puede borrar ni sobrescribir su portada mientras la copia está pendiente
select set_config('storage.allow_delete_query', 'true', true);
update storage.objects set owner = pg_temp.u(1) where bucket_id in ('covers', 'avatars') and name like pg_temp.u(1) || '/%';
select pg_temp.login(1);
set local role authenticated;
delete from storage.objects where bucket_id = 'covers' and name = pg_temp.u(1) || '/cv.jpg';
update storage.objects set metadata = '{"x":1}'::jsonb where bucket_id = 'covers' and name = pg_temp.u(1) || '/cv.jpg';
reset role;
select pg_temp.chk(exists (select 1 from storage.objects where bucket_id = 'covers' and name = pg_temp.u(1) || '/cv.jpg' and metadata is null), 'RLS: ni borrar ni sobrescribir la portada con copia pendiente');

-- copia hecha: queda anotada y un reporte sobre una persona no borra el original
create function pg_temp.done(r uuid) returns text language plpgsql as $$
declare q record;
begin
  select * into q from public.evidence_copy_queue where report_id = r and bucket = 'covers';
  if not found then return 'sin fila'; end if;
  return public.evidence_copy_done(q.id, jsonb_build_object('bucket', 'report-evidence', 'path', r || '/covers/' || q.path, 'src_bucket', 'covers', 'src_path', q.path))::text;
end $$;
select pg_temp.chk(pg_temp.done(id) = 'false', 'reporte de perfil: el original no se borra') from r;
select pg_temp.chk(exists (select 1 from public.reports x, jsonb_array_elements(x.evidence) e where x.id = r.id and e ->> 'src_bucket' = 'covers'), 'la copia de la portada queda anotada') from r;

-- presupuesto de 1 000 000: una portada enorme se trata como texto literal, sin error
set local session_replication_role = replica;
alter table public.users drop constraint users_cover_url_too_long;
update public.users set cover_url = 'https://x.example.com/' || repeat('a', 1100000) where id = pg_temp.u(8);
set local session_replication_role = origin;
select pg_temp.chk(pg_temp.queue(pg_temp.report(6, 8)) = '-', 'portada de más de 1 000 000: el reporte se crea y no copia nada');
select 'MD5|' || p.proname || ' ' || md5(p.prosrc) from pg_proc p where p.proname in ('report_content', 'report_evidence_files') order by 1;
SQL
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
cat <<'SQL'
select pg_temp.chk((select md5(prosrc) from pg_proc where proname = 'report_evidence_files') = 'b187e6f9325ecdba5061ccbd7cbb42e9'
  and (select md5(prosrc) from pg_proc where proname = 'report_content') = 'f825265f670c8e78a20d8cc2d146fa4c', 'el rollback deja las dos funciones como estaban');
SQL
cat "$M" 2>/dev/null
echo "select pg_temp.chk((select prosrc from pg_proc where proname = 'report_content') like '%cover_url%', 'la 314 se vuelve a aplicar');"
echo "rollback;"
} > "$TMP"
run_sql "$TMP"; s=$?; rm -f "$TMP"; exit $s
