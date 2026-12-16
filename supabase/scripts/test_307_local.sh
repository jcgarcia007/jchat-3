#!/usr/bin/env bash
# Prueba LOCAL de la migración 307 (desnudo adulto, rechazo manual con evidencia, fotos en reportes de persona de Match). UNA transacción con ROLLBACK:
# aplica 306 y 307 dos veces, prueba, rollback de la 307 y de la 306 (orden inverso) y vuelve a aplicar. Solo contra el contenedor local.
#   bash supabase/scripts/test_307_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M6="$ROOT/supabase/migrations/306_evidence_copy_on_report.sql"
R6="$ROOT/supabase/rollbacks/306_evidence_copy_on_report_rollback.sql"
M="$ROOT/supabase/migrations/307_adult_nudity_and_match_evidence.sql"
R="$ROOT/supabase/rollbacks/307_adult_nudity_and_match_evidence_rollback.sql"

TMP=$(mktemp)
{
echo '\set ON_ERROR_STOP on'
echo 'begin;'
cat "$M6"; cat "$M" 2>/dev/null; cat "$M6"; cat "$M" 2>/dev/null
# AFTER_SQL=<archivo>: migración posterior que se carga encima (p. ej. la 309) para correr estos mismos casos con ella
[ -n "${AFTER_SQL:-}" ] && cat "$AFTER_SQL"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e3070000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.c(n int) returns uuid language sql as $$ select ('c3070000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.obj(b text, p text) returns void language sql as $$ insert into storage.objects (bucket_id, name) values (b, p) $$;
create function pg_temp.q(r uuid) returns int language sql as $$ select count(*)::int from public.evidence_copy_queue where report_id = r $$;
create function pg_temp.used(b text, p text) returns boolean language sql as $$ select exists (select 1 from public.chat_media_paths_in_use(b, array[p])) $$;
create function pg_temp.entry(r uuid, b text, p text) returns jsonb language sql as $$ select jsonb_build_object('bucket', 'report-evidence', 'path', r || '/' || b || '/' || p, 'src_bucket', b, 'src_path', p) $$;
create function pg_temp.hold(r uuid) returns boolean language sql as $$ select public.report_in_hold(status, reason, resolution, resolved_at, created_at) from public.reports where id = r $$;
-- resolver como el panel (RPC con un admin); devuelve 'ok' o el error
create function pg_temp.resolve(r uuid, v text) returns text language plpgsql as $$
begin
  perform public.admin_resolve_report(r, v, null); return 'ok';
exception when others then return sqlerrm; end $$;
create function pg_temp.rep(n int, reported int, typ text, reason text, content uuid, snap jsonb) returns uuid language sql as $$
  insert into public.reports (id, reporter_id, reported_user_id, content_type, content_id, reason, status, snapshot)
  values (pg_temp.c(n), pg_temp.u(5), pg_temp.u(reported), typ, content, reason, 'pending', snap) returning id $$;

insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u307' || n || '@example.com' from generate_series(1, 9) n;
insert into public.users (id, username) select pg_temp.u(n), 'u307_' || n from generate_series(1, 9) n on conflict (id) do nothing;
insert into public.admin_roles (user_id, role) values (pg_temp.u(9), 'super_admin');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);

-- ───────── 1. permisos y cron ─────────
select pg_temp.chk(to_regprocedure('public.evidence_release_adult_nudity()') is not null and not has_function_privilege('authenticated', 'public.evidence_release_adult_nudity()', 'execute') and not has_function_privilege('anon', 'public.evidence_release_adult_nudity()', 'execute'), '1: la liberación solo la ejecuta service_role');
select pg_temp.chk((select count(*) = 1 from cron.job where jobname = 'evidence-release-adult-nudity' and schedule = '17 * * * *'), '1: cron cada hora, una sola vez');

-- ───────── 2. quién puede usar adult_nudity ─────────
select pg_temp.rep(1, 1, 'dm_message', 'sexual_content', pg_temp.c(101), '{}'), pg_temp.rep(2, 1, 'match_photo', 'child_safety', pg_temp.c(102), '{}'),
       pg_temp.rep(3, 1, 'match', 'minor: x', null, null), pg_temp.rep(4, 1, 'post', 'spam', pg_temp.c(104), '{}'),
       pg_temp.rep(5, 1, 'match', 'explicit: foto', null, null), pg_temp.rep(6, 1, 'post', 'sexual_content', pg_temp.c(106), '{}');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(2), 'adult_nudity') = 'adult_nudity_not_allowed', '2: child_safety, rechazado por el servidor');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(3), 'adult_nudity') = 'adult_nudity_not_allowed', '2: minor, rechazado');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(4), 'adult_nudity') = 'adult_nudity_not_allowed', '2: otro motivo (spam), rechazado');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(6), 'escalated_ncmec') = 'ok' and pg_temp.resolve(pg_temp.c(6), 'adult_nudity') = 'adult_nudity_not_allowed', '2: ya escalado a NCMEC, rechazado');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(6), 'no_action') = 'ok' and pg_temp.resolve(pg_temp.c(6), 'adult_nudity') = 'adult_nudity_not_allowed', '2: escalado y luego cambiado, sigue rechazado');
do $$ begin
  update public.reports set status = 'resolved', resolution = 'adult_nudity', resolved_at = now() where id = pg_temp.c(2);
  insert into t_out values (false, '2: un UPDATE directo (política del admin) tampoco puede');
exception when others then insert into t_out values (sqlerrm = 'adult_nudity_not_allowed', '2: un UPDATE directo (política del admin) tampoco puede');
end $$;
do $$ begin
  update public.reports set resolution = 'adult_nudity' where id = pg_temp.c(1);
  insert into t_out values (false, '2: no vale en un reporte que sigue pendiente');
exception when others then insert into t_out values (sqlerrm = 'adult_nudity_not_allowed', '2: no vale en un reporte que sigue pendiente');
end $$;
select pg_temp.chk(pg_temp.resolve(pg_temp.c(1), 'adult_nudity') = 'ok' and pg_temp.resolve(pg_temp.c(5), 'adult_nudity') = 'ok', '2: sexual_content y explicit (Match), permitido');
do $$ begin
  update public.reports set reason = 'child_safety' where id = pg_temp.c(1);
  insert into t_out values (false, '2: no se puede pasar a child_safety conservando adult_nudity');
exception when others then insert into t_out values (sqlerrm = 'adult_nudity_not_allowed', '2: no se puede pasar a child_safety conservando adult_nudity');
end $$;

-- ───────── 3. hold, copia y 7 días ─────────
select pg_temp.chk(not pg_temp.hold(pg_temp.c(1)), '3: con adult_nudity sale del hold');
select pg_temp.chk(pg_temp.resolve(pg_temp.c(1), 'no_action') = 'ok' and pg_temp.hold(pg_temp.c(1)), '3: cambiar a otra resolución lo devuelve al hold');
select pg_temp.chk(public.report_in_hold('resolved', 'child_safety', 'adult_nudity', now(), now()) and public.report_in_hold('resolved', 'minor: x', 'adult_nudity', now(), now()), '3: child_safety y minor nunca salen del hold, ni por error');
select pg_temp.chk(public.report_in_hold('pending', 'sexual_content', null, null, now()) and public.report_in_hold('resolved', 'sexual_content', 'no_action', now() - interval '300 days', now()), '3: pendiente y «sin acción» como antes');
select pg_temp.obj('dm-media', 'conv/' || pg_temp.u(2) || '/a.jpg'), pg_temp.obj('match-photos', pg_temp.u(2) || '/m.webp'), pg_temp.obj('match-photos', pg_temp.u(2) || '/n.webp');
select pg_temp.rep(11, 2, 'dm_message', 'sexual_content', pg_temp.c(111), '{}'), pg_temp.rep(12, 2, 'dm_message', 'sexual_content', pg_temp.c(112), '{}'),
       pg_temp.rep(13, 2, 'dm_message', 'sexual_content', pg_temp.c(113), '{}');
update public.reports set evidence = jsonb_build_array(pg_temp.entry(id, 'dm-media', 'conv/' || pg_temp.u(2) || '/a.jpg')) where id in (pg_temp.c(11), pg_temp.c(12), pg_temp.c(13));
select pg_temp.resolve(pg_temp.c(11), 'adult_nudity'), pg_temp.resolve(pg_temp.c(12), 'adult_nudity'), pg_temp.resolve(pg_temp.c(13), 'no_action');
update public.reports set resolved_at = now() - interval '6 days 23 hours' where id = pg_temp.c(12);
update public.reports set resolved_at = now() - interval '7 days 1 minute' where id in (pg_temp.c(11), pg_temp.c(13));
insert into public.evidence_copy_queue (report_id, bucket, path) values (pg_temp.c(11), 'match-photos', pg_temp.u(2) || '/n.webp');
select public.evidence_release_adult_nudity();
select pg_temp.chk((select evidence = '[]'::jsonb from public.reports where id = pg_temp.c(11)) and exists (select 1 from public.evidence_purge_queue where path = pg_temp.c(11) || '/dm-media/conv/' || pg_temp.u(2) || '/a.jpg'), '3: a los 7 días la copia va a la cola de borrado y el reporte la suelta');
select pg_temp.chk((select jsonb_array_length(evidence) = 1 from public.reports where id = pg_temp.c(12)), '3: antes de los 7 días no se toca');
select pg_temp.chk((select jsonb_array_length(evidence) = 1 from public.reports where id = pg_temp.c(13)), '3: «sin acción» no se libera nunca');
select pg_temp.chk(pg_temp.q(pg_temp.c(11)) = 0 and exists (select 1 from public.evidence_purge_queue where path = pg_temp.c(11) || '/match-photos/' || pg_temp.u(2) || '/n.webp'), '3: una copia aún pendiente se cancela (y su destino, por si acaso, se purga)');
select pg_temp.chk(exists (select 1 from public.chat_media_purge_queue where bucket = 'match-photos' and path = pg_temp.u(2) || '/n.webp') and not pg_temp.used('match-photos', pg_temp.u(2) || '/n.webp'), '3: un original de Match huérfano se borra');
select pg_temp.chk((select status = 'resolved' and resolution = 'adult_nudity' and snapshot is not null from public.reports where id = pg_temp.c(11)), '3: el registro del reporte se conserva');
select public.evidence_release_adult_nudity();
select pg_temp.chk((select count(*) = 1 from public.evidence_purge_queue where path like pg_temp.c(11) || '/dm-media/%'), '3: repetir no duplica');

-- ───────── 4. retention_purge: el registro, 1 año ─────────
select pg_temp.rep(14, 3, 'post', 'sexual_content', pg_temp.c(114), '{}'), pg_temp.rep(15, 3, 'post', 'sexual_content', pg_temp.c(115), '{}'), pg_temp.rep(16, 3, 'post', 'sexual_content', pg_temp.c(116), '{}');
select pg_temp.resolve(pg_temp.c(14), 'adult_nudity'), pg_temp.resolve(pg_temp.c(15), 'no_action'), pg_temp.resolve(pg_temp.c(16), 'adult_nudity');
update public.reports set resolved_at = now() - interval '366 days' where id in (pg_temp.c(14), pg_temp.c(15));
update public.reports set resolved_at = now() - interval '364 days' where id = pg_temp.c(16);
select public.retention_purge();
select pg_temp.chk(not exists (select 1 from public.reports where id = pg_temp.c(14)) and exists (select 1 from public.reports where id = pg_temp.c(15)) and exists (select 1 from public.reports where id = pg_temp.c(16)), '4: adult_nudity se borra al año; sexual_content sin acción sigue (730 d)');

-- «explicit» (el motivo de Match) es contenido sexual: mismo hold y mismo plazo
select pg_temp.chk(public.report_in_hold('resolved', 'explicit: foto', 'no_action', now(), now()) and not public.report_in_hold('resolved', 'explicit: foto', 'adult_nudity', now(), now()), '4: explicit entra en el hold como sexual_content');
select pg_temp.rep(17, 3, 'match', 'explicit', null, null), pg_temp.rep(18, 3, 'match', 'explicit', null, null);
select pg_temp.resolve(pg_temp.c(17), 'content_removed'), pg_temp.resolve(pg_temp.c(18), 'adult_nudity');
update public.reports set resolved_at = now() - interval '400 days' where id in (pg_temp.c(17), pg_temp.c(18));
select public.retention_purge();
select pg_temp.chk(exists (select 1 from public.reports where id = pg_temp.c(17)) and not exists (select 1 from public.reports where id = pg_temp.c(18)), '4: explicit confirmado dura 2 años; como desnudo adulto, 1 año');

-- ───────── 5. rechazo manual de Match ─────────
select pg_temp.obj('match-photos', pg_temp.u(4) || '/' || k || '.webp') from unnest(array['e','m','o','v']) k;
set local session_replication_role = replica;
insert into public.match_photos (id, user_id, path, status, needs_review)
  select pg_temp.c((200 + i)::int), pg_temp.u(4), pg_temp.u(4) || '/' || k || '.webp', case when k = 'v' then 'approved' else 'pending' end, k <> 'v'
  from unnest(array['e','m','o','v']) with ordinality x(k, i);
set local session_replication_role = origin;
select public.admin_review_match_photo(pg_temp.c(201), false, 'admin_explicit'), public.admin_review_match_photo(pg_temp.c(202), false, 'admin_minor'), public.admin_review_match_photo(pg_temp.c(203), false, 'borrosa');
select pg_temp.chk((select count(*) = 1 from public.reports where content_id = pg_temp.c(201) and content_type = 'match_photo' and reason = 'sexual_content' and priority = 'urgent' and reporter_id is null), '5: rechazo «explícita» → reporte sexual_content');
select pg_temp.chk((select count(*) = 1 from public.reports where content_id = pg_temp.c(202) and content_type = 'match_photo' and reason = 'child_safety' and priority = 'urgent'), '5: rechazo «posible menor» → reporte child_safety');
select pg_temp.chk(not exists (select 1 from public.reports where content_id = pg_temp.c(203)), '5: otro motivo → sin reporte');
select pg_temp.chk((select count(*) = 2 from public.evidence_copy_queue where bucket = 'match-photos' and path in (pg_temp.u(4) || '/e.webp', pg_temp.u(4) || '/m.webp')), '5: las dos quedan pendientes de copiar antes de borrarse');
select pg_temp.chk((select actor_id = pg_temp.u(9) and detail = 'admin_minor' from public.security_logs where action = 'match_photo_rejected' and target_id = pg_temp.c(202)), '5: quién lo decidió queda en security_logs');
select public.admin_review_match_photo(pg_temp.c(202), false, 'admin_minor');
select pg_temp.chk((select count(*) = 1 from public.reports where content_id = pg_temp.c(202)), '5: repetir no duplica');

-- ───────── 6. reporte de persona en Match ─────────
set local session_replication_role = replica;
insert into public.match_photos (id, user_id, path, status) values
  (pg_temp.c(211), pg_temp.u(6), pg_temp.u(6) || '/1.webp', 'approved'), (pg_temp.c(212), pg_temp.u(6), pg_temp.u(6) || '/2.webp', 'approved'),
  (pg_temp.c(213), pg_temp.u(6), pg_temp.u(6) || '/r.webp', 'rejected'), (pg_temp.c(214), pg_temp.u(7), pg_temp.u(7) || '/mine.webp', 'approved');
insert into public.businesses (id, owner_id, name, slug) values (pg_temp.c(20), pg_temp.u(8), 'u307', 'u307-slug');
insert into public.matches (business_id, user_a, user_b) values (pg_temp.c(20), least(pg_temp.u(6), pg_temp.u(7)), greatest(pg_temp.u(6), pg_temp.u(7)));
set local session_replication_role = origin;
select pg_temp.obj('match-photos', p) from unnest(array[pg_temp.u(6) || '/1.webp', pg_temp.u(6) || '/2.webp', pg_temp.u(6) || '/r.webp', pg_temp.u(7) || '/mine.webp']) p;
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(7), 'role', 'authenticated')::text, true);
create temp table t_m on commit drop as select public.match_report(pg_temp.c(20), pg_temp.u(6), 'explicit', null) as explicit_id;
alter table t_m add column minor_id uuid, add column other_id uuid;
update t_m set minor_id = public.match_report(pg_temp.c(20), pg_temp.u(6), 'minor', null), other_id = public.match_report(pg_temp.c(20), pg_temp.u(6), 'harassment', null);
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);
select pg_temp.chk((select count(*) = 2 and bool_and(path like pg_temp.u(6) || '/%') from public.evidence_copy_queue q, t_m where q.report_id = t_m.explicit_id), '6: explicit copia las 2 aprobadas de la persona reportada (ni la rechazada ni la de quien reporta)');
select pg_temp.chk((select pg_temp.q(minor_id) = 2 from t_m), '6: minor también');
select pg_temp.chk((select pg_temp.q(other_id) = 0 and (select snapshot is null from public.reports where id = other_id) from t_m), '6: harassment no copia fotos');
select pg_temp.chk((select public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = explicit_id and path = pg_temp.u(6) || '/1.webp'), pg_temp.entry(explicit_id, 'match-photos', pg_temp.u(6) || '/1.webp')) from t_m) = false
  and (select public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = minor_id and path = pg_temp.u(6) || '/1.webp'), pg_temp.entry(minor_id, 'match-photos', pg_temp.u(6) || '/1.webp')) from t_m) = false, '6: copiada, la foto aprobada NO se borra');
set local session_replication_role = replica;
delete from public.match_photos where id = pg_temp.c(212);
set local session_replication_role = origin;
select pg_temp.chk((select public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = explicit_id and path = pg_temp.u(6) || '/2.webp'), pg_temp.entry(explicit_id, 'match-photos', pg_temp.u(6) || '/2.webp')) from t_m) = false, '6: si otro reporte aún espera esa foto, no se borra');
select pg_temp.chk((select public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = minor_id and path = pg_temp.u(6) || '/2.webp'), pg_temp.entry(minor_id, 'match-photos', pg_temp.u(6) || '/2.webp')) from t_m), '6: la persona la borró: copiada por todos, el original sobra');
select pg_temp.chk(pg_temp.used('match-photos', pg_temp.u(6) || '/1.webp'), '6: chat-media-purge nunca borraría una foto de Match viva');
SQL
cat <<'SQL'
-- ───────── 8. hallazgos de la revisión independiente ─────────
select pg_temp.obj('match-photos', pg_temp.u(4) || '/s.webp');
set local session_replication_role = replica;
insert into public.match_photos (id, user_id, path, status) values (pg_temp.c(231), pg_temp.u(4), pg_temp.u(4) || '/s.webp', 'pending');
set local session_replication_role = origin;
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(4), 'role', 'authenticated')::text, true);
set local role authenticated;
do $$ begin
  insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason) values ('e3070000-0000-4000-8000-000000000004', 'e3070000-0000-4000-8000-000000000004', 'match_photo', 'c3070000-0000-4000-8000-000000000231', 'sexual_content');
  insert into t_out values (false, '8a: un cliente no puede insertar reportes match_photo');
exception when others then insert into t_out values (sqlerrm = 'invalid_content_type', '8a: un cliente no puede insertar reportes match_photo' || case when sqlerrm = 'invalid_content_type' then '' else ' [' || sqlerrm || ']' end);
end $$;
reset role;
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);
insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, status) values (pg_temp.u(5), pg_temp.u(4), 'match_photo', pg_temp.c(231), 'sexual_content', 'pending');
update public.match_photos set status = 'rejected', rejection_reason = 'auto_explicit' where id = pg_temp.c(231);
select pg_temp.chk((select count(*) = 1 from public.reports where content_id = pg_temp.c(231) and reporter_id is null and snapshot ->> 'media_url' = pg_temp.u(4) || '/s.webp'), '8a: un reporte vacío previo no impide el automático');
select pg_temp.chk(pg_temp.used('match-photos', pg_temp.u(4) || '/s.webp'), '8a: y el original queda retenido hasta copiarse');

set local statement_timeout = '3s';
do $$ begin
  insert into t_out select private.storage_url_text(repeat('%41', 30000)) = repeat('A', 30000), '8b: una URL enorme se normaliza sin agotar el tiempo';
  insert into t_out select length(private.storage_url_text(repeat('é', 80000) || '%41')) > 0, '8b: texto largo no ASCII, tampoco';
  insert into t_out select private.storage_url_text(repeat('a/', 50000) || repeat('../', 33000) || 'z') = repeat('a/', 17000) || 'z', '8b: muchos «..» tampoco';
exception when query_canceled then insert into t_out values (false, '8b: una URL enorme se normaliza sin agotar el tiempo');
end $$;
set local statement_timeout = 0;

select pg_temp.rep(31, 6, 'match', 'harassment', null, null), pg_temp.rep(32, 6, 'match', 'explicit', null, null);
update public.reports set business_id = pg_temp.c(20) where id in (pg_temp.c(31), pg_temp.c(32));
select pg_temp.resolve(pg_temp.c(32), 'adult_nudity');
update public.reports set resolved_at = now() - interval '6 days' where id = pg_temp.c(32);
set local session_replication_role = replica;
insert into public.rooms (id, business_id, name) values (pg_temp.c(40), pg_temp.c(20), 'r');
insert into public.messages (id, room_id, user_id, type, body) values (pg_temp.c(41), pg_temp.c(40), pg_temp.u(6), 'tod_draw', 'x');
set local session_replication_role = origin;
select pg_temp.rep(33, 6, 'message', 'sexual_content', pg_temp.c(41), '{}');
update public.reports set business_id = pg_temp.c(20) where id = pg_temp.c(33);
select pg_temp.resolve(pg_temp.c(33), 'adult_nudity');
update public.reports set resolved_at = now() - interval '6 days' where id = pg_temp.c(33);
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(8), 'role', 'authenticated')::text, true);
-- intento de cierre del dueño (u8); devuelve 'ok' o el error
create function pg_temp.own(f text, r uuid) returns text language plpgsql as $$
begin
  if f = 'tod' then perform public.tod_resolve_report(r, 'dismissed'); else perform public.match_resolve_report(r, 'resolved'); end if;
  return 'ok';
exception when others then return sqlerrm; end $$;
select pg_temp.chk(pg_temp.own('match', pg_temp.c(31)) = 'ok' and pg_temp.own('match', pg_temp.c(32)) = 'platform_review_only' and pg_temp.own('tod', pg_temp.c(33)) = 'platform_review_only', '8c: el dueño cierra harassment, no los graves');
select pg_temp.chk((select resolved_at is not null and resolution = 'venue_owner_resolved' and resolved_by = pg_temp.u(8) from public.reports where id = pg_temp.c(31)), '8c: cerrar desde el local pone fecha (si no, nunca se purgaba)');
select pg_temp.chk((select status = 'resolved' and resolved_at < now() - interval '5 days' from public.reports where id = pg_temp.c(32)), '8c: el dueño no toca un Match ya resuelto' || (select ' [' || status || ' ' || resolution || ' ' || (now() - resolved_at) || ']' from public.reports where id = pg_temp.c(32)));
select pg_temp.chk((select status = 'resolved' and resolved_at < now() - interval '5 days' and resolved_by = pg_temp.u(9) from public.reports where id = pg_temp.c(33)), '8d: ni alarga los 7 días de uno de Verdad o Reto' || (select ' [' || status || ' ' || resolution || ' ' || (now() - resolved_at) || ' ' || (resolved_by = pg_temp.u(9)) || ']' from public.reports where id = pg_temp.c(33)));
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);

select pg_temp.obj('dm-media', 'conv9/' || pg_temp.u(6) || '/z.jpg'), pg_temp.obj('dm-media', 'conv9/' || pg_temp.u(6) || '/late.jpg');
select pg_temp.rep(34, 6, 'dm_message', 'sexual_content', pg_temp.c(134), '{}');
insert into public.evidence_copy_queue (report_id, bucket, path) values (pg_temp.c(34), 'dm-media', 'conv9/' || pg_temp.u(6) || '/z.jpg');
select pg_temp.chk((select public.evidence_copy_done((select id from public.evidence_copy_queue where report_id = pg_temp.c(34)), pg_temp.entry(pg_temp.c(34), 'dm-media', 'conv9/' || pg_temp.u(6) || '/z.jpg'))), '8e: original huérfano');
select pg_temp.chk(exists (select 1 from public.chat_media_purge_queue where bucket = 'dm-media' and path = 'conv9/' || pg_temp.u(6) || '/z.jpg'), '8e: queda además en cola de purga por si el borrado falla');
select public.evidence_copy_done(gen_random_uuid(), pg_temp.entry(pg_temp.c(34), 'dm-media', 'conv9/' || pg_temp.u(6) || '/late.jpg'));
select pg_temp.chk(exists (select 1 from public.evidence_purge_queue where path = pg_temp.c(34) || '/dm-media/conv9/' || pg_temp.u(6) || '/late.jpg'), '8f: una copia que llega después de cancelada se borra');
select public.evidence_copy_done(gen_random_uuid(), pg_temp.entry(pg_temp.c(34), 'dm-media', 'conv9/' || pg_temp.u(6) || '/z.jpg'));
select pg_temp.chk(not exists (select 1 from public.evidence_purge_queue where path = pg_temp.c(34) || '/dm-media/conv9/' || pg_temp.u(6) || '/z.jpg'), '8f: pero nunca una copia anotada en el reporte');
-- ───────── 9. segunda pasada de la revisión: relleno de la dirección ─────────
select pg_temp.obj('profile-media', pg_temp.u(6) || '/tab.jpg'), pg_temp.obj('profile-media', pg_temp.u(6) || '/real.jpg');
select pg_temp.rep(35, 6, 'post', 'child_safety', pg_temp.c(135), jsonb_build_object('media_urls', jsonb_build_array('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(6) || '/' || repeat(E'\t', 200000) || 'tab.jpg')));
select pg_temp.chk(exists (select 1 from public.evidence_copy_queue where report_id = pg_temp.c(35) and path = pg_temp.u(6) || '/tab.jpg'), '9a: rellenar con tabuladores no evita la copia');
create temp table t_big on commit drop as select jsonb_build_object('media_urls',
  (select jsonb_agg(repeat('%41/', 49000) || g) from generate_series(1, 60) g)
  || jsonb_build_array('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(6) || '/r%65al.jpg')) as j;
set local statement_timeout = '8s';
do $$ begin
  perform pg_temp.rep(36, 6, 'post', 'child_safety', pg_temp.c(136), (select j from t_big));
  insert into t_out values (true, '9b: 60 direcciones enormes no tumban el reporte');
exception when query_canceled then insert into t_out values (false, '9b: 60 direcciones enormes no tumban el reporte');
end $$;
set local statement_timeout = 0;
select pg_temp.chk(exists (select 1 from public.evidence_copy_queue where report_id = pg_temp.c(36) and path = pg_temp.u(6) || '/real.jpg'), '9b: y la dirección normal (codificada) se copia igual');
-- 9d: la consulta y el fragmento no llegan al servidor: por largos que sean, no cuentan
select pg_temp.obj('profile-media', pg_temp.u(6) || '/frag.jpg'), pg_temp.obj('profile-media', pg_temp.u(6) || '/query.jpg');
select pg_temp.rep(37, 6, 'post', 'child_safety', pg_temp.c(137), jsonb_build_object('media_urls', jsonb_build_array('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(6) || '/%66rag.jpg#' || repeat('a', 1500000))));
select pg_temp.rep(38, 6, 'post', 'child_safety', pg_temp.c(138), jsonb_build_object('media_urls', jsonb_build_array('https://h/storage/v1/object/public/profile-media/' || pg_temp.u(6) || '/%71uery.jpg?' || repeat('a', 250000))));
select pg_temp.chk(exists (select 1 from public.evidence_copy_queue where report_id = pg_temp.c(37) and path = pg_temp.u(6) || '/frag.jpg'), '9d: un fragmento enorme no evita la copia');
select pg_temp.chk(exists (select 1 from public.evidence_copy_queue where report_id = pg_temp.c(38) and path = pg_temp.u(6) || '/query.jpg'), '9d: una consulta enorme tampoco');
select pg_temp.chk(pg_get_functiondef('public.reports_enqueue_evidence'::regproc) ~ 'when query_canceled or others', '9c: un tiempo agotado al apuntar la evidencia no tumba el reporte');
-- ───────── 10. E6i: el dueño del local no cierra reportes graves ni los que son contra él o suyos ─────────
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);
select pg_temp.rep(50, 6, 'match', 'minor', null, null), pg_temp.rep(51, 6, 'match', 'explicit: foto', null, null),
       pg_temp.rep(52, 8, 'match', 'harassment', null, null), pg_temp.rep(53, 6, 'match', 'harassment', null, null),
       pg_temp.rep(54, 6, 'match', 'spam', null, null), pg_temp.rep(55, 6, 'match', 'Child_Safety', null, null), pg_temp.rep(56, 6, 'match', 'sexual_content', null, null);
update public.reports set reporter_id = pg_temp.u(8) where id = pg_temp.c(53);
set local session_replication_role = replica;
insert into public.messages (id, room_id, user_id, type, body) select pg_temp.c(n + 100), pg_temp.c(40), pg_temp.u(6), 'tod_draw', 'x' from generate_series(60, 63) n;
set local session_replication_role = origin;
select pg_temp.rep(60, 6, 'message', 'child_safety', pg_temp.c(160), '{}'), pg_temp.rep(61, 6, 'message', 'sexual_content', pg_temp.c(161), '{}'),
       pg_temp.rep(62, 8, 'message', 'harassment', pg_temp.c(162), '{}'), pg_temp.rep(63, 6, 'message', 'harassment', pg_temp.c(163), '{}');
update public.reports set business_id = pg_temp.c(20) where id in (select pg_temp.c(n) from generate_series(50, 63) n);
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(8), 'role', 'authenticated')::text, true);
select pg_temp.chk((select pg_temp.own('match', pg_temp.c(50)) = 'platform_review_only' and pg_temp.own('match', pg_temp.c(51)) = 'platform_review_only'
  and pg_temp.own('match', pg_temp.c(55)) = 'platform_review_only' and pg_temp.own('match', pg_temp.c(56)) = 'platform_review_only'), '10: Match minor, explicit, child_safety y sexual_content, rechazados');
select pg_temp.chk(pg_temp.own('match', pg_temp.c(52)) = 'platform_review_only', '10: contra el propio dueño, rechazado');
select pg_temp.chk(pg_temp.own('match', pg_temp.c(53)) = 'platform_review_only', '10: creado por el propio dueño, rechazado');
select pg_temp.chk((select pg_temp.own('tod', pg_temp.c(60)) = 'platform_review_only' and pg_temp.own('tod', pg_temp.c(61)) = 'platform_review_only' and pg_temp.own('tod', pg_temp.c(62)) = 'platform_review_only'), '10: Verdad o Reto child_safety, sexual_content y contra el dueño, rechazados');
create temp table t_own63 on commit drop as select pg_temp.own('tod', pg_temp.c(63)) as r;  -- aparte: la subconsulta se evaluaría antes que la llamada
select pg_temp.chk((select r = 'ok' from t_own63) and (select resolution = 'venue_owner_dismissed' and resolved_at is not null and resolved_by = pg_temp.u(8) from public.reports where id = pg_temp.c(63)), '10: Verdad o Reto harassment, permitido con fecha y resolución');
select pg_temp.chk(to_regprocedure('public.owner_platform_reports(uuid)') is not null, '10: el panel puede saber cuáles son');
create temp table t_locked (id uuid) on commit drop; grant all on t_locked to public;
do $$ begin insert into t_locked select * from public.owner_platform_reports(pg_temp.c(20)); exception when undefined_function then null; end $$;
select pg_temp.chk((select count(*) = 9 from t_locked where id in (select pg_temp.c(n) from unnest(array[50,51,52,53,55,56,60,61,62]) n)) and not exists (select 1 from t_locked where id in (pg_temp.c(54), pg_temp.c(63))), '10: la lista coincide con lo que se rechaza');
-- expulsar también cerraba reportes: los graves y los suyos siguen pendientes, el resto queda cerrado con fecha
select public.match_kick(pg_temp.c(20), pg_temp.u(6), null);
select pg_temp.chk((select bool_and(status = 'pending') from public.reports where id in (pg_temp.c(50), pg_temp.c(51), pg_temp.c(53), pg_temp.c(55), pg_temp.c(56))), '10: expulsar no cierra los graves ni los suyos');
select pg_temp.chk((select status = 'resolved' and resolution = 'venue_owner_resolved' and resolved_at is not null and resolved_by = pg_temp.u(8) from public.reports where id = pg_temp.c(54)), '10: expulsar cierra el ordinario con fecha y resolución');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(7), 'role', 'authenticated')::text, true);
do $$ begin
  perform * from public.owner_platform_reports(pg_temp.c(20));
  insert into t_out select not exists (select 1 from public.owner_platform_reports(pg_temp.c(20))), '10: quien no es el dueño no recibe nada';
exception when undefined_function then insert into t_out values (false, '10: quien no es el dueño no recibe nada');
end $$;
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(9), 'role', 'authenticated')::text, true);
select pg_temp.chk((select bool_and(pg_temp.resolve(pg_temp.c(n), 'no_action') = 'ok') from unnest(array[50,51,52,53,55,56,60,61,62]) n), '10: el equipo de JChat sí puede cerrarlos todos');
SQL
echo 'create temp table t_keep on commit drop as select 1;'
cat "$R" 2>/dev/null
cat <<'SQL'
select pg_temp.chk(to_regprocedure('public.evidence_release_adult_nudity()') is null and not exists (select 1 from cron.job where jobname = 'evidence-release-adult-nudity')
  and pg_get_functiondef('public.report_in_hold(text,text,text,timestamptz,timestamptz)'::regprocedure) not like '%adult_nudity%' and pg_get_functiondef('public.retention_purge()'::regprocedure) not like '%adult_nudity%'
  and pg_get_functiondef('public.match_report(uuid,uuid,text,text)'::regprocedure) not like '%media_urls%', '7: el rollback de la 307 lo deja como la 306');
delete from public.evidence_copy_queue;
SQL
cat "$R6"
cat <<'SQL'
select pg_temp.chk(to_regclass('public.evidence_copy_queue') is null, '7: después, el rollback de la 306');
SQL
cat "$M6"; cat "$M" 2>/dev/null; cat "$M6"; cat "$M" 2>/dev/null   # partiendo de 305 (sin 306 ni 307): en orden, dos veces
cat <<'SQL'
select pg_temp.chk(to_regprocedure('public.evidence_release_adult_nudity()') is not null and to_regclass('public.evidence_copy_queue') is not null, '7: 306 y 307 se aplican otra vez');
select 'MD5|' || p.oid::regprocedure || '|' || md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','private') and p.proname in ('report_in_hold','admin_resolve_report','reports_adult_nudity_guard','retention_purge','evidence_release_adult_nudity','match_report','report_evidence_files','evidence_copy_done','match_photo_auto_report','chat_media_paths_in_use','reports_client_sanitize','match_resolve_report','tod_resolve_report','match_kick','report_platform_only','owner_platform_reports','storage_url_text') order by 1;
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
