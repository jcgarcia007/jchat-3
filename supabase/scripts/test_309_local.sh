#!/usr/bin/env bash
# Prueba LOCAL de la migración 309 (la copia de evidencia se anota aunque el recorrido final no termine). UNA transacción con ROLLBACK:
# corre los mismos casos con la función de la 307 y con la de la 309 y compara; reproduce el ataque; rollback y reaplicar. Solo el contenedor local
# (con 306, 307 y 308 ya aplicadas). Tarda cerca de un minuto: el caso de ataque agota a propósito los 8 s de la función anterior.
#   bash supabase/scripts/test_309_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/309_evidence_done_bounded_scan.sql"
R="$ROOT/supabase/rollbacks/309_evidence_done_bounded_scan_rollback.sql"

TMP=$(mktemp)
{
echo '\set ON_ERROR_STOP on'
echo 'begin;'
cat <<'SQL'
-- el resultado sale como NOTICE: un «rollback to savepoint» no lo borra
create function pg_temp.chk(c boolean, n text) returns void language plpgsql as $$ begin raise notice 'RESULT|%|%', case when coalesce(c, false) then 'ok' else 'FAIL' end, n; end $$;
-- filas que hayan dejado otras pruebas en la base local: fuera solo dentro de esta transacción (se deshace)
delete from public.security_logs where action = 'evidence_orphan_check_unfinished';
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3090000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3090000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.entry(r uuid, b text, p text) returns jsonb language sql as $$ select jsonb_build_object('bucket', 'report-evidence', 'path', r || '/' || b || '/' || p, 'src_bucket', b, 'src_path', p) $$;
create function pg_temp.enc(s text) returns text language sql as $$ select replace(s, 'z', '%7A') $$;
-- reporte + fila de cola para (bucket, path); el contenido por defecto NO existe (ya borrado)
create function pg_temp.mk(n int, typ text, b text, p text, content uuid default null, nocontent boolean default false) returns uuid language sql as $$
  insert into public.reports (id, reported_user_id, content_type, content_id, reason, status) values
    (pg_temp.c(n), pg_temp.u(1), typ, case when nocontent then null else coalesce(content, gen_random_uuid()) end, 'spam', 'pending');
  insert into public.evidence_copy_queue (id, report_id, bucket, path) values (pg_temp.c(1000 + n), pg_temp.c(n), b, p) returning id $$;
-- llama como evidence-copy y devuelve todo lo observable
create function pg_temp.run(n int, b text, p text, with_entry boolean default true) returns text language plpgsql as $$
declare v boolean;
begin
  v := public.evidence_copy_done(pg_temp.c(1000 + n), case when with_entry then pg_temp.entry(pg_temp.c(n), b, p) end);
  return format('ret=%s evidencia=%s cola=%s purga=%s purgaev=%s', v,
    (select coalesce(jsonb_array_length(evidence), -1) from public.reports where id = pg_temp.c(n)),
    (select count(*) from public.evidence_copy_queue where id = pg_temp.c(1000 + n)),
    (select count(*) from public.chat_media_purge_queue where bucket = b and path = p),
    (select count(*) from public.evidence_purge_queue where path = pg_temp.c(n) || '/' || b || '/' || p));
end $$;

set local session_replication_role = replica;
insert into auth.users (id, instance_id, aud, role, email) select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u309' || n || '@example.com' from generate_series(1, 3) n;
insert into public.users (id, username) select pg_temp.u(n), 'u309_' || n from generate_series(1, 3) n on conflict (id) do nothing;
set local session_replication_role = origin;

-- ───────── casos sin ataque: la misma batería con la función anterior y con la nueva ─────────
create function pg_temp.cases() returns table (name text, res text) language plpgsql as $$
declare
  uid text := pg_temp.u(1)::text; b text; p text; n int := 0;
  r record;
begin
  set local session_replication_role = replica;
  insert into public.posts (id, user_id, media_urls) values (pg_temp.c(500), pg_temp.u(2), array['https://h/a.jpg']);
  insert into public.messages (id, room_id, user_id, type, body) values (pg_temp.c(501), pg_temp.c(900), pg_temp.u(2), 'text', 'x');
  insert into public.dm_messages (id, conversation_id, sender_id, body) values (pg_temp.c(502), pg_temp.c(901), pg_temp.u(2), 'x');
  insert into public.stories (id, user_id, media_url) values (pg_temp.c(503), pg_temp.u(2), 'https://h/s.jpg');
  set local session_replication_role = origin;

  -- contenido borrado y sin más usos, por bucket
  for r in select * from (values
      ('huérfano dm-media', 'dm-media', 'conv/' || uid || '/1z.jpg', 'dm_message'),
      ('huérfano voice-notes', 'voice-notes', 'room/r/' || uid || '/1z.m4a', 'message'),
      ('huérfano post-media de chat', 'post-media', uid || '/1z.jpg', 'message'),
      ('huérfano post-media de local', 'post-media', uid || '/business/b/1z.jpg', 'post'),
      ('huérfano profile-media', 'profile-media', uid || '/1z.jpg', 'post'),
      ('huérfano de historia', 'profile-media', uid || '/2z.jpg', 'story'),
      ('bucket que no se borra', 'avatars', uid || '/1z.jpg', 'post'),
      ('reporte de persona', 'profile-media', uid || '/3z.jpg', 'user')) as t(nm, b, p, typ)
  loop
    n := n + 1; perform pg_temp.mk(n, r.typ, r.b, r.p);
    name := r.nm; res := pg_temp.run(n, r.b, r.p); return next;
  end loop;
  -- contenido que aún existe
  for r in select * from (values ('post', 500), ('message', 501), ('dm_message', 502), ('story', 503)) as t(typ, cid) loop
    n := n + 1; p := uid || '/vivo' || n || '.jpg'; perform pg_temp.mk(n, r.typ, 'post-media', p, pg_temp.c(r.cid));
    name := 'contenido vivo: ' || r.typ; res := pg_temp.run(n, 'post-media', p); return next;
  end loop;
  -- archivo en uso por otra fila (normal y codificada)
  for r in select * from (values ('mensaje'), ('mensaje codificado'), ('dm foto'), ('dm voz'), ('publicación'), ('publicación codificada'), ('historia'), ('avatar'), ('avatar codificado')) as t(nm) loop
    n := n + 1; p := uid || '/uso' || n || 'z.jpg'; b := case when r.nm like 'dm%' then 'dm-media' else 'post-media' end;
    set local session_replication_role = replica;
    case
      when r.nm like 'mensaje%' then insert into public.messages (room_id, user_id, type, body, media_url) values (pg_temp.c(900), pg_temp.u(2), 'photo', 'x', 'https://h/storage/v1/object/public/post-media/' || case when r.nm like '%codificad%' then pg_temp.enc(p) else p end);
      when r.nm = 'dm foto' then insert into public.dm_messages (conversation_id, sender_id, body, media_url) values (pg_temp.c(901), pg_temp.u(2), 'x', p);
      when r.nm = 'dm voz' then insert into public.dm_messages (conversation_id, sender_id, body, voice_url) values (pg_temp.c(901), pg_temp.u(2), 'x', p);
      when r.nm like 'publicación%' then insert into public.posts (user_id, media_urls) values (pg_temp.u(2), array['https://h/x.jpg', 'https://h/storage/v1/object/public/post-media/' || case when r.nm like '%codificad%' then pg_temp.enc(p) else p end]);
      when r.nm = 'historia' then insert into public.stories (user_id, media_url) values (pg_temp.u(2), 'https://h/storage/v1/object/public/post-media/' || p);
      else update public.users set avatar_url = 'https://h/storage/v1/object/public/post-media/' || case when r.nm like '%codificad%' then pg_temp.enc(p) else p end where id = pg_temp.u(3);
    end case;
    set local session_replication_role = origin;
    perform pg_temp.mk(n, case when b = 'dm-media' then 'dm_message' else 'post' end, b, p);
    name := 'en uso por ' || r.nm; res := pg_temp.run(n, b, p); return next;
  end loop;
  -- sin contenido, sin entrada (ya anotada) y con la entrada ausente
  n := n + 1; p := uid || '/sinid.jpg'; perform pg_temp.mk(n, 'post', 'post-media', p, null, true); name := 'reporte sin content_id'; res := pg_temp.run(n, 'post-media', p); return next;
  n := n + 1; p := uid || '/yaz.jpg'; perform pg_temp.mk(n, 'post', 'post-media', p);
  update public.reports set evidence = jsonb_build_array(pg_temp.entry(pg_temp.c(n), 'post-media', p)) where id = pg_temp.c(n);
  name := 'ya anotada (p_entry null)'; res := pg_temp.run(n, 'post-media', p, false); return next;
  n := n + 1; p := uid || '/nada.jpg'; perform pg_temp.mk(n, 'post', 'post-media', p); name := 'sin entrada y sin anotar'; res := pg_temp.run(n, 'post-media', p, false); return next;
  -- fila cancelada: la copia que llega tarde se borra; la anotada no
  n := n + 1; p := uid || '/cancel.jpg'; perform pg_temp.mk(n, 'post', 'post-media', p); delete from public.evidence_copy_queue where id = pg_temp.c(1000 + n);
  name := 'fila cancelada'; res := pg_temp.run(n, 'post-media', p); return next;
  -- dos reportes del mismo archivo
  p := uid || '/dosz.jpg'; n := n + 1; perform pg_temp.mk(n, 'post', 'post-media', p); n := n + 1; perform pg_temp.mk(n, 'post', 'post-media', p);
  name := 'dos reportes: el primero'; res := pg_temp.run(n - 1, 'post-media', p); return next;
  name := 'dos reportes: el segundo'; res := pg_temp.run(n, 'post-media', p); return next;
  -- fotos de Match
  set local session_replication_role = replica;
  insert into public.match_photos (user_id, path, status) values (pg_temp.u(1), uid || '/rej.jpg', 'rejected'), (pg_temp.u(1), uid || '/ok.jpg', 'approved');
  set local session_replication_role = origin;
  for r in select * from (values ('match rechazada', 'match_photo', '/rej.jpg'), ('match aprobada', 'match_photo', '/ok.jpg'), ('match otro tipo', 'post', '/otro.jpg')) as t(nm, typ, f) loop
    n := n + 1; p := uid || r.f; perform pg_temp.mk(n, r.typ, 'match-photos', p); name := r.nm; res := pg_temp.run(n, 'match-photos', p); return next;
  end loop;
end $$;
SQL
# función de la 307 (con la base local ya en 309, el rollback la restaura), batería, deshacer
cat "$R" 2>/dev/null
cat <<'SQL'
create temp table t_old (name text, res text) on commit drop;
create temp table t_new (name text, res text) on commit drop;
select md5(prosrc) as old_md5 from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure \gset
select pg_temp.chk(:'old_md5' = '825b3e61d6ea2bfbb3b4887c20c31a1d', 'partida: la función es la de la 307');
savepoint s;
select json_agg(t) as j from pg_temp.cases() t \gset
rollback to savepoint s;
insert into t_old select * from json_to_recordset(:'j') as x(name text, res text);

-- ───────── ataque: 500 publicaciones con 10 direcciones de 2048, codificadas ─────────
create function pg_temp.attack() returns void language plpgsql as $$
begin
  set local session_replication_role = replica;
  insert into public.posts (user_id, media_urls)
    select pg_temp.u(2), array_fill(left('https://h/' || repeat('%41/', 600), 2048), array[10]) from generate_series(1, 500);
  set local session_replication_role = origin;
  insert into storage.objects (bucket_id, name) values ('profile-media', pg_temp.u(1) || '/atk.jpg'), ('dm-media', 'conv/' || pg_temp.u(1) || '/atk.jpg');
  perform pg_temp.mk(601, 'post', 'profile-media', pg_temp.u(1) || '/atk.jpg');
end $$;
savepoint atk;
select pg_temp.attack();
set local statement_timeout = '8s';
do $$ begin
  perform pg_temp.run(601, 'profile-media', pg_temp.u(1) || '/atk.jpg');
  perform pg_temp.chk(false, 'rojo: la función anterior pasa de 8 s y pierde la anotación');
exception when query_canceled then
  perform pg_temp.chk((select evidence = '[]'::jsonb from public.reports where id = pg_temp.c(601)) and exists (select 1 from public.evidence_copy_queue where id = pg_temp.c(1601)),
    'rojo: la función anterior pasa de 8 s y pierde la anotación');
end $$;
set local statement_timeout = 0;
rollback to savepoint atk;
SQL
cat "$M" 2>/dev/null; cat "$M" 2>/dev/null
cat <<'SQL'
savepoint s2;
select json_agg(t) as j2 from pg_temp.cases() t \gset
rollback to savepoint s2;
insert into t_new select * from json_to_recordset(:'j2') as x(name text, res text);
select pg_temp.chk(o.res = n.res, 'igual que la 307 · ' || o.name || ' → ' || o.res || case when o.res = n.res then '' else ' | ahora ' || n.res end) from t_old o join t_new n using (name);
select pg_temp.chk((select count(*) from t_old) = 30 and (select count(*) from t_new) = 30, 'la batería tiene 30 casos en las dos');
select pg_temp.chk(not exists (select 1 from public.security_logs where action = 'evidence_orphan_check_unfinished'), 'sin ataque no se registra nada');

-- ───────── ataque con la 309 ─────────
savepoint atk2;
select pg_temp.attack();
set local statement_timeout = '8s';
create temp table t_atk (res text, ms int) on commit drop;
do $$ declare t timestamptz := clock_timestamp(); v text; begin
  v := pg_temp.run(601, 'profile-media', pg_temp.u(1) || '/atk.jpg');
  insert into t_atk values (v, (extract(epoch from clock_timestamp() - t) * 1000)::int);
exception when query_canceled then insert into t_atk values ('AGOTADO', 8000);
end $$;
set local statement_timeout = 0;
select 'MEDIDA|bajo ataque (5000 direcciones): ' || ms || ' ms' from t_atk;
select pg_temp.chk((select res = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0' from t_atk), 'verde: queda anotada, devuelve false, sin fila de cola' || (select ' [' || res || ']' from t_atk));
select pg_temp.chk((select ms between 2900 and 4500 from t_atk), 'el recorrido se corta por su propio tope de 3 s');
select pg_temp.chk(exists (select 1 from storage.objects where bucket_id = 'profile-media' and name = pg_temp.u(1) || '/atk.jpg'), 'el original sigue');
create function pg_temp.logs(b text, p text) returns int language sql as $$ select count(*)::int from public.security_logs where action = 'evidence_orphan_check_unfinished' and target_id = md5(b || '/' || p)::uuid $$;
select pg_temp.chk(pg_temp.logs('profile-media', pg_temp.u(1) || '/atk.jpg') = 1, 'un registro');
select pg_temp.chk((select detail = 'profile-media 57014' and actor_id is null and target_type = 'evidence_original' from public.security_logs where action = 'evidence_orphan_check_unfinished'), 'sin datos personales: bucket y código de error');
-- segundo intento con la misma fila: nada nuevo
select pg_temp.chk(pg_temp.run(601, 'profile-media', pg_temp.u(1) || '/atk.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0' and pg_temp.logs('profile-media', pg_temp.u(1) || '/atk.jpg') = 1, 'un segundo intento no duplica nada');
-- otro reporte del mismo archivo: se anota, sin segundo registro
select pg_temp.mk(602, 'post', 'profile-media', pg_temp.u(1) || '/atk.jpg');
select pg_temp.chk(pg_temp.run(602, 'profile-media', pg_temp.u(1) || '/atk.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0' and pg_temp.logs('profile-media', pg_temp.u(1) || '/atk.jpg') = 1, 'un registro por archivo, no por reporte');
-- dm-media: privado, chat-media-purge comprueba exacto → se encola para que no quede huérfano
select pg_temp.mk(603, 'dm_message', 'dm-media', 'conv/' || pg_temp.u(1) || '/atk.jpg');
select pg_temp.chk(pg_temp.run(603, 'dm-media', 'conv/' || pg_temp.u(1) || '/atk.jpg') = 'ret=f evidencia=1 cola=0 purga=1 purgaev=0', 'corte en dm-media: anotada, false, y a la cola de chat-media-purge');
select pg_temp.chk(not exists (select 1 from public.chat_media_paths_in_use('dm-media', array['conv/' || pg_temp.u(1) || '/atk.jpg'])), 'y su comprobación la deja borrar (nadie la usa)');
-- el tiempo límite del rol salta antes que el tope propio
select pg_temp.mk(604, 'post', 'profile-media', pg_temp.u(1) || '/rol.jpg');
set local statement_timeout = '1s';
do $$ begin perform pg_temp.chk(pg_temp.run(604, 'profile-media', pg_temp.u(1) || '/rol.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0', 'con un límite de 1 s también queda anotada');
exception when query_canceled then perform pg_temp.chk(false, 'con un límite de 1 s también queda anotada'); end $$;
set local statement_timeout = 0;
rollback to savepoint atk2;

-- ───────── otro fallo dentro del recorrido ─────────
savepoint boom;
create or replace function private.storage_url_text(p_raw text) returns text language plpgsql immutable set search_path to '' as $$ begin raise exception 'boom' using errcode = 'XX000'; end $$;
set local session_replication_role = replica;
insert into public.stories (user_id, media_url) values (pg_temp.u(2), 'https://h/s.jpg');
set local session_replication_role = origin;
select pg_temp.mk(605, 'post', 'profile-media', pg_temp.u(1) || '/err.jpg');
do $$ begin perform pg_temp.chk(pg_temp.run(605, 'profile-media', pg_temp.u(1) || '/err.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0', 'un error cualquiera en el recorrido no deshace la anotación');
exception when others then perform pg_temp.chk(false, 'un error cualquiera en el recorrido no deshace la anotación'); end $$;
select pg_temp.chk((select detail = 'profile-media XX000' from public.security_logs where action = 'evidence_orphan_check_unfinished' and target_id = md5('profile-media/' || pg_temp.u(1) || '/err.jpg')::uuid), 'y queda registrado con su código');
rollback to savepoint boom;
-- ───────── fallan las escrituras de después (cola de purga, registro): la anotación se queda igual ─────────
savepoint wr;
create function pg_temp.boom() returns trigger language plpgsql as $$ begin raise exception 'boom' using errcode = tg_argv[0]; end $$;
create trigger t309_purge before insert on public.chat_media_purge_queue for each row execute function pg_temp.boom('XX000');
select pg_temp.mk(606, 'dm_message', 'dm-media', 'conv/' || pg_temp.u(1) || '/w1.jpg');
do $$ begin perform pg_temp.chk(pg_temp.run(606, 'dm-media', 'conv/' || pg_temp.u(1) || '/w1.jpg') = 'ret=t evidencia=1 cola=0 purga=0 purgaev=0', 'falla la cola de purga (camino normal): anotada y devuelve true');
exception when others then perform pg_temp.chk(false, 'falla la cola de purga (camino normal): anotada y devuelve true'); end $$;
create or replace function private.storage_url_text(p_raw text) returns text language plpgsql immutable set search_path to '' as $$ begin raise exception 'x' using errcode = 'XX000'; end $$;
set local session_replication_role = replica;
insert into public.stories (user_id, media_url) values (pg_temp.u(2), 'https://h/s.jpg');
set local session_replication_role = origin;
select pg_temp.mk(607, 'dm_message', 'dm-media', 'conv/' || pg_temp.u(1) || '/w2.jpg');
do $$ begin perform pg_temp.chk(pg_temp.run(607, 'dm-media', 'conv/' || pg_temp.u(1) || '/w2.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0', 'falla la cola de purga (recorrido cortado): anotada y devuelve false');
exception when others then perform pg_temp.chk(false, 'falla la cola de purga (recorrido cortado): anotada y devuelve false'); end $$;
drop trigger t309_purge on public.chat_media_purge_queue;
create trigger t309_log before insert on public.security_logs for each row execute function pg_temp.boom('57014');
select pg_temp.mk(608, 'post', 'profile-media', pg_temp.u(1) || '/w3.jpg');
do $$ begin perform pg_temp.chk(pg_temp.run(608, 'profile-media', pg_temp.u(1) || '/w3.jpg') = 'ret=f evidencia=1 cola=0 purga=0 purgaev=0', 'se agota el tiempo al registrar: anotada igual');
exception when query_canceled or others then perform pg_temp.chk(false, 'se agota el tiempo al registrar: anotada igual'); end $$;
rollback to savepoint wr;
select pg_temp.chk(not has_function_privilege('authenticated', 'public.evidence_copy_done(uuid,jsonb)', 'execute') and has_function_privilege('service_role', 'public.evidence_copy_done(uuid,jsonb)', 'execute'), 'permisos como antes: solo service_role');
select 'MD5|309|' || md5(prosrc) from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
SQL
cat "$R" 2>/dev/null; cat "$R" 2>/dev/null
cat <<'SQL'
select pg_temp.chk(md5(prosrc) = '825b3e61d6ea2bfbb3b4887c20c31a1d', 'el rollback deja el md5 de la 307') from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
SQL
cat "$M" 2>/dev/null
cat <<'SQL'
select pg_temp.chk(md5(prosrc) <> '825b3e61d6ea2bfbb3b4887c20c31a1d', 'la 309 se vuelve a aplicar') from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
rm -f "$TMP"
OUT=$(echo "$OUT" | sed -e 's/^.*NOTICE:  RESULT|/RESULT|/')
echo "$OUT" | grep -E -A3 "ERROR|FATAL" | head -30
echo "$OUT" | grep -o 'MEDIDA|.*' | sed -e 's/^MEDIDA|/  medida: /'
echo "$OUT" | grep '^RESULT|FAIL|' | sed -e 's/^RESULT|FAIL|/  ✗ /' | head -40
[ "${VERBOSE:-0}" = 1 ] && echo "$OUT" | grep '^RESULT|ok|' | sed -e 's/^RESULT|ok|/  ✓ /'
echo "$OUT" | grep '^MD5|' | sed -e 's/^MD5|309|/  md5 prosrc con la 309: /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c '^ERROR\|^psql.*ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
