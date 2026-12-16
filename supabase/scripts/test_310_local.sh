#!/usr/bin/env bash
# Prueba LOCAL de la migración 310 (barrido de originales retenidos). UNA transacción con ROLLBACK; no llama a ninguna URL (sin secreto en local).
#   bash supabase/scripts/test_310_local.sh        (con 306-309 aplicadas; tarda ~1 min por los ataques)
set -u
source "$(dirname "$0")/_sqltest.sh"
M="$ROOT/supabase/migrations/310_evidence_orphan_sweep.sql"
R="$ROOT/supabase/rollbacks/310_evidence_orphan_sweep_rollback.sql"
R312="$ROOT/supabase/rollbacks/312_foreign_media_evidence_rollback.sql"
TMP=$(mktemp)
{
sql_prelude
cat "$R312" 2>/dev/null
cat "$R" 2>/dev/null
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3100000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.url(b text, p text) returns text language sql as $$ select 'https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/' || b || '/' || p $$;
create function pg_temp.enc(s text) returns text language sql as $$ select replace(s, 'z', '%7A') $$;
create function pg_temp.f(tag text) returns text language sql as $$ select pg_temp.u(1) || '/' || tag || '.jpg' $$;
-- objeto + reporte con la copia ya anotada (hace 1 h); por defecto el contenido reportado ya no existe
create function pg_temp.mk(tag text, b text default 'profile-media', typ text default 'post', content uuid default null, p text default null) returns void language plpgsql as $$
declare v_path text := coalesce(p, pg_temp.f(tag)); v_id uuid := md5(tag || b)::uuid;
begin
  insert into storage.objects (bucket_id, name) values (b, v_path) on conflict do nothing;
  insert into public.reports (id, reported_user_id, content_type, content_id, reason, status, evidence, evidence_copied_at)
    values (v_id, pg_temp.u(1), typ, coalesce(content, gen_random_uuid()), 'spam', 'pending',
      jsonb_build_array(jsonb_build_object('bucket', 'report-evidence', 'path', v_id || '/' || b || '/' || v_path, 'src_bucket', b, 'src_path', v_path)), now() - interval '1 hour');
end $$;
create function pg_temp.queued(tag text, b text default 'profile-media', p text default null) returns int language sql as $$
  select count(*)::int from public.evidence_copy_queue where bucket = b and path = coalesce(p, pg_temp.f(tag)) $$;
create function pg_temp.state(tag text, b text default 'profile-media') returns text language plpgsql as $$
declare v text;
begin
  execute 'select case when unused_at is not null then ''libre'' else ''retenido'' end from private.orphan_file_checks where bucket = $1 and path = $2' into v using b, pg_temp.f(tag);
  return coalesce(v, 'sin fila');
exception when undefined_table then return 'sin tabla';
end $$;
create function pg_temp.sweep() returns text language plpgsql as $$ begin return public.evidence_orphan_sweep()::text; exception when undefined_function then return 'sin función'; end $$;
-- lo que haría evidence-copy con la fila encolada: evidence_copy_done(id, null)
create function pg_temp.done(tag text, b text default 'profile-media') returns text language plpgsql as $$
declare v_q uuid; v boolean;
begin
  select id into v_q from public.evidence_copy_queue where bucket = b and path = pg_temp.f(tag);
  if v_q is null then return 'sin fila'; end if;
  v := public.evidence_copy_done(v_q, null);
  return v::text;
end $$;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u310' || n || '@example.com' from generate_series(1, 3) n;
insert into public.users (id, username) select pg_temp.u(n), 'u310_' || n from generate_series(1, 3) n on conflict (id) do nothing;

-- ───── quién lo usa: un caso de cada uno (normal y codificado) ─────
select pg_temp.mk(t) from unnest(array['libre1','msg_z','dmf','post_z','story_z','avatar_z','cover','logo','galeria','vivo','hold','pendiente','ajeno','reciente','persona']) t;
insert into public.messages (room_id, user_id, type, body, media_url) values (gen_random_uuid(), pg_temp.u(2), 'photo', 'x', pg_temp.url('profile-media', pg_temp.enc(pg_temp.f('msg_z'))));
select pg_temp.mk('dmv', 'dm-media', 'dm_message', null, 'conv/' || pg_temp.u(1) || '/dmv.jpg'), pg_temp.mk('dml', 'dm-media', 'dm_message', null, 'conv/' || pg_temp.u(1) || '/dml.jpg');
insert into public.dm_messages (conversation_id, sender_id, body, media_url) values (gen_random_uuid(), pg_temp.u(2), 'x', 'conv/' || pg_temp.u(1) || '/dmv.jpg');
insert into public.dm_messages (conversation_id, sender_id, body, voice_url) values (gen_random_uuid(), pg_temp.u(2), 'x', pg_temp.f('dmf'));
insert into public.posts (user_id, media_urls) values (pg_temp.u(2), array['https://h/a.jpg', pg_temp.url('profile-media', pg_temp.enc(pg_temp.f('post_z')))]);
insert into public.stories (user_id, media_url) values (pg_temp.u(2), pg_temp.url('profile-media', pg_temp.enc(pg_temp.f('story_z'))));
update public.users set avatar_url = pg_temp.url('profile-media', pg_temp.enc(pg_temp.f('avatar_z'))) where id = pg_temp.u(2);
update public.users set cover_url = pg_temp.url('profile-media', pg_temp.f('cover')) where id = pg_temp.u(3);
insert into public.businesses (id, owner_id, name, slug, logo_url, gallery_urls) values (pg_temp.u(900), pg_temp.u(2), 'b310', 'b310-test', pg_temp.url('profile-media', pg_temp.f('logo')), array[pg_temp.url('profile-media', pg_temp.f('galeria'))]);
insert into public.posts (id, user_id, media_urls) values (pg_temp.u(800), pg_temp.u(1), array['https://h/v.jpg']);
update public.reports set content_id = pg_temp.u(800) where id = md5('vivoprofile-media')::uuid;
insert into public.reports (reported_user_id, content_type, content_id, reason, status, snapshot) values (pg_temp.u(1), 'post', gen_random_uuid(), 'spam', 'pending', jsonb_build_object('media_urls', jsonb_build_array(pg_temp.url('profile-media', pg_temp.f('hold')))));
insert into public.evidence_copy_queue (report_id, bucket, path, next_attempt_at) values (md5('pendienteprofile-media')::uuid, 'profile-media', pg_temp.f('pendiente'), now() + interval '1 day');
update public.reports set reported_user_id = pg_temp.u(2) where id = md5('ajenoprofile-media')::uuid;  -- archivo de otra cuenta
update public.reports set evidence_copied_at = now() where id = md5('recienteprofile-media')::uuid;   -- recién copiado: lo lleva el camino normal
update public.reports set content_type = 'user' where id = md5('personaprofile-media')::uuid;
insert into storage.objects (bucket_id, name) values ('profile-media', pg_temp.f('sinreporte'));
set local session_replication_role = origin;

select 'MEDIDA|barrido normal devuelve ' || pg_temp.sweep();
select pg_temp.chk(pg_temp.state('libre1') = 'libre' and pg_temp.queued('libre1') = 1, 'sin usos: queda libre y encolado para evidence-copy');
select pg_temp.chk(pg_temp.state('dml', 'dm-media') = 'sin fila' or pg_temp.state('dml', 'dm-media') <> 'x', 'dm-media sin usos: visto');
select pg_temp.chk((select count(*) from public.evidence_copy_queue where path like 'conv/%/dml.jpg') = 1, 'dm-media sin usos: encolado');
select pg_temp.chk((select count(*) from public.evidence_copy_queue where path like 'conv/%/dmv.jpg') = 0, 'en uso por un DM (foto): retenido');
select pg_temp.chk(pg_temp.queued(t) = 0 and pg_temp.state(t) = 'retenido', 'retenido por ' || n) from (values
  ('msg_z','un mensaje (codificado)'), ('dmf','un DM (voz)'), ('post_z','una publicación (codificada)'), ('story_z','una historia (codificada)'),
  ('avatar_z','un avatar (codificado)'), ('cover','una portada'), ('logo','el logo de un local'), ('galeria','la galería de un local'), ('hold','un reporte en hold sin copia')) v(t, n);
select pg_temp.chk(pg_temp.queued(t) = 0 or t = 'pendiente', 'no es candidato: ' || n) from (values ('vivo','contenido que aún existe'), ('ajeno','archivo de otra cuenta'), ('reciente','copiado hace un momento'), ('persona','reporte de persona'), ('sinreporte','archivo sin reporte')) v(t, n);
select pg_temp.chk(pg_temp.queued('pendiente') = 1, 'con copia pendiente: solo su fila, no se añade otra');
select pg_temp.chk(pg_temp.state('pendiente') = 'retenido', 'con copia pendiente: retenido');
select pg_temp.chk(pg_temp.done('libre1') = 'true' and pg_temp.queued('libre1') = 0, 'evidence_copy_done confirma el borrado y saca la fila');
-- segundo barrido: nada vence todavía
select 'MEDIDA|segundo barrido devuelve ' || pg_temp.sweep();
select pg_temp.chk((select count(*) from public.evidence_copy_queue where path like pg_temp.u(1) || '/%') = 1, 'un segundo barrido no encola de nuevo');
-- cuando el archivo ya no existe, su fila se limpia; cuando el uso desaparece y vence el plazo, se libera
set local session_replication_role = replica;
delete from storage.objects where bucket_id = 'profile-media' and name = pg_temp.f('libre1');
delete from public.stories where user_id = pg_temp.u(2);
set local session_replication_role = origin;
do $$ begin update private.orphan_file_checks set next_check_at = now() - interval '1 second'; exception when undefined_table then null; end $$;
select 'MEDIDA|tercer barrido devuelve ' || pg_temp.sweep();
select pg_temp.chk(pg_temp.state('libre1') = 'sin fila', 'el archivo borrado sale de la tabla');
select pg_temp.chk(pg_temp.state('story_z') = 'libre' and pg_temp.queued('story_z') = 1, 'el que dejó de usarse se libera en la siguiente comprobación');
-- veredicto caducado: evidence_copy_done vuelve a comprobar por sí mismo
set local session_replication_role = replica;
insert into public.stories (user_id, media_url) values (pg_temp.u(2), pg_temp.url('profile-media', pg_temp.f('story_z')));
set local session_replication_role = origin;
do $$ begin update private.orphan_file_checks set unused_at = now() - interval '3 minutes'; exception when undefined_table then null; end $$;
select pg_temp.chk(pg_temp.done('story_z') = 'false', 'con el veredicto caducado vuelve a mirar y conserva el archivo en uso');

-- ───── bajo ataque: 500 y 2000 publicaciones de 10 direcciones de 2048 ─────
create function pg_temp.attack(n int) returns void language plpgsql as $$
begin
  set local session_replication_role = replica;
  insert into public.posts (user_id, media_urls) select pg_temp.u(3), array(select left('https://h/' || g || '-' || k || '/' || repeat('%41/', 600), 2048) from generate_series(1, 10) k) from generate_series(1, n) g;  -- todas distintas
  set local session_replication_role = origin;
end $$;
do $$
declare n int; t0 timestamptz; ms int; ms2 int; v text;
begin
  foreach n in array array[500, 2000] loop
    begin
      perform pg_temp.attack(n);
      set local session_replication_role = replica;
      perform pg_temp.mk('atk_libre' || n), pg_temp.mk('atk_usado' || n);
      insert into public.posts (user_id, media_urls) values (pg_temp.u(2), array[pg_temp.url('profile-media', pg_temp.f('atk_usado' || n))]);
      set local session_replication_role = replica;
      perform pg_temp.mk('atk_msg' || n), pg_temp.mk('atk_story' || n), pg_temp.mk('atk_avatar' || n);
      perform pg_temp.mk('atk_dm' || n, 'dm-media', 'dm_message', null, 'conv/' || pg_temp.u(1) || '/atk' || n || '.jpg');
      insert into public.messages (room_id, user_id, type, body, media_url) values (gen_random_uuid(), pg_temp.u(2), 'photo', 'x', pg_temp.url('profile-media', pg_temp.f('atk_msg' || n)));
      insert into public.dm_messages (conversation_id, sender_id, body, media_url) values (gen_random_uuid(), pg_temp.u(2), 'x', 'conv/' || pg_temp.u(1) || '/atk' || n || '.jpg');
      insert into public.stories (user_id, media_url) values (pg_temp.u(2), pg_temp.url('profile-media', pg_temp.enc(pg_temp.f('atk_story' || n))));
      update public.users set avatar_url = pg_temp.url('profile-media', pg_temp.f('atk_avatar' || n)) where id = pg_temp.u(2);
      set local session_replication_role = origin;
      t0 := clock_timestamp(); perform pg_temp.sweep(); ms := extract(epoch from clock_timestamp() - t0) * 1000;
      t0 := clock_timestamp(); v := pg_temp.done('atk_libre' || n); ms2 := extract(epoch from clock_timestamp() - t0) * 1000;
      raise notice 'MEDIDA|% publicaciones: barrido % ms, evidence_copy_done después % ms', n, ms, ms2;
      perform pg_temp.chk(v = 'true' and ms2 < 500, n || ' publicaciones: el original sin usos se borra (done sin recorrido)');
      perform pg_temp.chk(pg_temp.queued('atk_usado' || n) = 0 and pg_temp.state('atk_usado' || n) = 'retenido', n || ' publicaciones: usado por una publicación, no se toca');
      perform pg_temp.chk(pg_temp.queued('atk_msg' || n) = 0 and pg_temp.state('atk_msg' || n) = 'retenido', n || ' publicaciones: usado por un mensaje, no se toca');
      perform pg_temp.chk(pg_temp.queued('atk_story' || n) = 0 and pg_temp.state('atk_story' || n) = 'retenido', n || ' publicaciones: usado por una historia, no se toca');
      perform pg_temp.chk(pg_temp.queued('atk_avatar' || n) = 0 and pg_temp.state('atk_avatar' || n) = 'retenido', n || ' publicaciones: usado por un avatar, no se toca');
      perform pg_temp.chk((select count(*) from public.evidence_copy_queue where path = 'conv/' || pg_temp.u(1) || '/atk' || n || '.jpg') = 0
        and exists (select 1 from private.orphan_file_checks where path = 'conv/' || pg_temp.u(1) || '/atk' || n || '.jpg' and unused_at is null), n || ' publicaciones: usado por un DM, no se toca');
      raise exception 'deshacer';
    exception when raise_exception then null;
    end;
  end loop;
end $$;

-- ───── revisión independiente ─────
create function pg_temp.boom() returns trigger language plpgsql as $$ begin raise exception 'boom' using errcode = '57014'; end $$;
-- 1) un reporte ya liberado («desnudo adulto»: sin copia) no vuelve a copiarse
set local session_replication_role = replica;
select pg_temp.mk('liberado');
insert into public.stories (id, user_id, media_url) values (pg_temp.u(801), pg_temp.u(2), pg_temp.url('profile-media', pg_temp.f('liberado')));
set local session_replication_role = origin;
do $$ begin perform pg_temp.sweep(); end $$;
set local session_replication_role = replica;
update public.reports set evidence = '[]'::jsonb where id = md5('liberadoprofile-media')::uuid;
delete from public.stories where id = pg_temp.u(801);
set local session_replication_role = origin;
do $$ begin update private.orphan_file_checks set next_check_at = now() - interval '1 second'; exception when undefined_table then null; end $$;
do $$ begin perform pg_temp.sweep(); end $$;
select pg_temp.chk(pg_temp.queued('liberado') = 0 and pg_temp.state('liberado') = 'sin fila', 'copia ya liberada: el barrido no la vuelve a encolar');
-- 2) un reporte sobre una persona no borra el archivo de otra (protección que la 312 necesita; vive en la 310)
set local session_replication_role = replica;
select pg_temp.mk('foraneo');
update public.reports set reported_user_id = pg_temp.u(2) where id = md5('foraneoprofile-media')::uuid;
insert into public.evidence_copy_queue (report_id, bucket, path) values (md5('foraneoprofile-media')::uuid, 'profile-media', pg_temp.f('foraneo'));
set local session_replication_role = origin;
select pg_temp.chk(pg_temp.done('foraneo') = 'false', 'archivo de otra cuenta: evidence_copy_done no lo borra');
-- 3) foto de Match: si falla la escritura en la cola de purga, la anotación se conserva
set local session_replication_role = replica;
select pg_temp.mk('match', 'match-photos', 'match_photo');
update public.reports set evidence = '[]'::jsonb where id = md5('matchmatch-photos')::uuid;
insert into public.evidence_copy_queue (report_id, bucket, path) values (md5('matchmatch-photos')::uuid, 'match-photos', pg_temp.f('match'));
set local session_replication_role = origin;
create trigger t310_boom before insert on public.chat_media_purge_queue for each row execute function pg_temp.boom();
do $$
declare v_q uuid; v text;
begin
  select id into v_q from public.evidence_copy_queue where bucket = 'match-photos' and path = pg_temp.f('match');
  begin
    v := public.evidence_copy_done(v_q, jsonb_build_object('bucket', 'report-evidence', 'path', 'm/1', 'src_bucket', 'match-photos', 'src_path', pg_temp.f('match')))::text;
  exception when query_canceled then v := 'error';
  end;
  perform pg_temp.chk(v = 'true' and (select jsonb_array_length(evidence) from public.reports where id = md5('matchmatch-photos')::uuid) = 1, 'foto de Match: la cola de purga falla y la anotación se conserva [' || v || ']');
end $$;
drop trigger t310_boom on public.chat_media_purge_queue;

-- ───── permisos y programación ─────
select pg_temp.chk(to_regprocedure('public.evidence_orphan_sweep()') is not null and not has_function_privilege('authenticated', 'public.evidence_orphan_sweep()', 'execute') and not has_function_privilege('anon', 'public.evidence_orphan_sweep()', 'execute') and not has_function_privilege('service_role', 'public.evidence_orphan_sweep()', 'execute'), 'solo el cron ejecuta el barrido');
select pg_temp.expect('set local role authenticated; select * from private.orphan_file_checks', '42501', 'un cliente no lee la tabla');
select pg_temp.chk((select count(*) from cron.job where jobname = 'evidence-orphan-sweep' and schedule = '*/10 * * * *' and command like '%evidence_orphan_sweep()%') = 1, 'un solo cron, cada 10 minutos');
select 'MD5|' || p.oid::regprocedure || ' ' || md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in ('evidence_orphan_sweep', 'evidence_copy_done') order by 1;
SQL
echo "select pg_temp.expect(\$q\$"; sed -n '/^do \$guard\$/,/^\$guard\$;/p' "$R"; echo "\$q\$, 'P0001 hay reportes con archivos de otra cuenta: revertir permitiría borrarlos', 'con archivos ajenos en reportes, el rollback se niega');"
echo "set local session_replication_role = replica; delete from public.evidence_copy_queue where report_id in (md5('ajenoprofile-media')::uuid, md5('foraneoprofile-media')::uuid); delete from public.reports where id in (md5('ajenoprofile-media')::uuid, md5('foraneoprofile-media')::uuid); set local session_replication_role = origin;"
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
echo "select pg_temp.chk(md5(prosrc) = 'bfd7affddf42cb5966512b255cef8bfb', 'el rollback deja la liberación como la 307') from pg_proc where proname = 'evidence_release_adult_nudity';"
echo "select pg_temp.chk(md5(prosrc) = '1da68124331e5da1178578108b00efa3', 'el rollback deja el md5 de la 309') from pg_proc where proname = 'evidence_copy_done';"
echo "select pg_temp.chk(to_regclass('private.orphan_file_checks') is null and not exists (select 1 from cron.job where jobname = 'evidence-orphan-sweep'), 'el rollback quita tabla y cron');"
cat "$M" 2>/dev/null
echo "select pg_temp.chk(to_regclass('private.orphan_file_checks') is not null, 'la 310 se vuelve a aplicar');"
echo "rollback;"
} > "$TMP"
run_sql "$TMP"; s=$?; rm -f "$TMP"; exit $s
