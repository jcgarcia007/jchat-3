#!/usr/bin/env bash
# Prueba LOCAL de la migración 293 (reportar reseñas). TODO dentro de UNA transacción que termina en ROLLBACK.
#   (a) sin 293: 'review' se rechaza (estado de producción) y los seis tipos anteriores funcionan
#   (b) con 293: reportar reseña, deduplicado, propia / oculta / bloqueos / anónimo / 'other'; ocultar desde moderación; regresión de los seis tipos
#   (c) 293 dos veces, rollback (definiciones idénticas a las de antes, grants iguales) y 293 otra vez
# Solo contra el contenedor local.   bash supabase/scripts/test_293_local.sh      SKIP_MIGRATION=1 → sin aplicar 293 (ver fallar la parte b)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
M="$ROOT/supabase/migrations/293_report_review.sql"
R="$ROOT/supabase/rollbacks/293_report_review_rollback.sql"
mig() { [ -n "${SKIP_MIGRATION:-}" ] || cat "$1"; }
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat <<'SQL'
grant execute on function pg_temp.t_raises(text,text,text), pg_temp.t_ok(boolean,text,text) to anon, authenticated;
select pg_temp.seed_venue();                                  -- user 1 = owner
select pg_temp.seed_user(n) from generate_series(2, 7) n;     -- 2 reporter (A) · 3 author (B) · 4 blocked A · 5 admin · 6 blocked BY A · 7 other
create function pg_temp.biz() returns uuid language sql as $$ select '10000000-0000-4000-8000-000000000001'::uuid $$;
create function pg_temp.rid(n int) returns uuid language sql as $$ select ('b2930000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
grant execute on function pg_temp.rid(integer), pg_temp.uid(integer), pg_temp.biz(), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.t_raises(text,text,text), pg_temp.t_ok(boolean,text,text) to anon, authenticated;
do $$ begin
  insert into public.admin_roles (user_id, role) values (pg_temp.uid(5), 'super_admin');
  insert into public.blocks (blocker_id, blocked_id) values (pg_temp.uid(4), pg_temp.uid(2)), (pg_temp.uid(2), pg_temp.uid(6));
  insert into public.reviews (id, user_id, business_id, rating, body, status, response) values
    (pg_temp.rid(2), pg_temp.uid(2), pg_temp.biz(), 5, 'mine', 'visible', null),
    (pg_temp.rid(3), pg_temp.uid(3), pg_temp.biz(), 1, 'bad review', 'visible', 'thanks'),
    (pg_temp.rid(4), pg_temp.uid(4), pg_temp.biz(), 2, 'from a blocker', 'visible', null),
    (pg_temp.rid(6), pg_temp.uid(6), pg_temp.biz(), 2, 'from blocked', 'visible', null),
    (pg_temp.rid(7), pg_temp.uid(7), pg_temp.biz(), 3, 'already hidden', 'hidden', null);
  insert into public.posts (id, user_id, caption) values (pg_temp.rid(11), pg_temp.uid(3), 'post');
  insert into public.comments (id, post_id, user_id, body) values (pg_temp.rid(12), pg_temp.rid(11), pg_temp.uid(3), 'comment');
  insert into public.messages (id, room_id, user_id, body) values (pg_temp.rid(13), '10000000-0000-4000-8000-0000000000a1', pg_temp.uid(3), 'msg');
  insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.rid(14), pg_temp.uid(2), pg_temp.uid(3));
  insert into public.dm_messages (id, conversation_id, sender_id, body) values (pg_temp.rid(15), pg_temp.rid(14), pg_temp.uid(3), 'dm');
  insert into public.stories (id, user_id, media_url) values (pg_temp.rid(16), pg_temp.uid(3), 'x/s.jpg');
end $$;
select pg_temp.present(pg_temp.uid(2), 30);
-- si la base local ya tiene la 293, se deshace dentro de esta transacción: la prueba parte siempre del estado anterior
SQL
cat "$R"
cat <<'SQL'
-- definiciones y grants antes de la 293 (sin comentarios ni espacios, para comparar tras el rollback)
create temp table t_before on commit drop as
  select proname, md5(regexp_replace(regexp_replace(pg_get_functiondef(oid), '--[^' || chr(10) || ']*', '', 'g'), '\s+', '', 'g')) as body, proacl::text as acl
    from pg_proc where pronamespace = 'public'::regnamespace and proname in ('report_content','admin_hide_content','admin_report_content_exists');
create function pg_temp.six_types(p_phase text) returns void language plpgsql as $$
declare t record;
begin
  delete from public.reports where reporter_id = pg_temp.uid(2) and content_type <> 'review';
  for t in select * from (values ('user', pg_temp.uid(3)), ('post', pg_temp.rid(11)), ('comment', pg_temp.rid(12)),
                                 ('message', pg_temp.rid(13)), ('dm_message', pg_temp.rid(15)), ('story', pg_temp.rid(16))) v(kind, id) loop
    perform pg_temp.as_user(pg_temp.uid(2));
    begin
      perform public.report_content(t.kind, t.id, 'spam');
      perform pg_temp.as_service();
      perform pg_temp.t_ok((select count(*) = 1 from public.reports where reporter_id = pg_temp.uid(2) and content_type = t.kind and snapshot is not null
                             and status = 'pending'), p_phase || ' · regresión: ' || t.kind || ' se puede reportar (con snapshot)');
    exception when others then
      perform pg_temp.as_service();
      perform pg_temp.t_ok(false, p_phase || ' · regresión: ' || t.kind, sqlerrm);
    end;
  end loop;
end $$;

-- (a) estado anterior
select pg_temp.as_user(pg_temp.uid(2));
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(3), 'spam')$q$, 'invalid_content_type', 'a · sin 293 una reseña no se puede reportar');
select pg_temp.as_service();
select pg_temp.six_types('a');
SQL
mig "$M"
cat <<'SQL'
-- (b) con 293
create function pg_temp.try_report(p_id uuid, p_reason text default 'spam', p_details text default null) returns text language plpgsql as $$
begin return public.report_content('review', p_id, p_reason, p_details)::text; exception when others then return 'ERR ' || sqlerrm; end $$;
grant execute on function pg_temp.try_report(uuid,text,text) to authenticated;
select pg_temp.as_user(pg_temp.uid(2));
select pg_temp.try_report(pg_temp.rid(3)) as first \gset
select pg_temp.try_report(pg_temp.rid(3), 'harassment') as second \gset
select pg_temp.t_ok(:'first' not like 'ERR%', 'b1 · A reporta la reseña de B', :'first');
select pg_temp.t_ok(:'second' = :'first', 'b2 · segundo reporte en 24 h devuelve el mismo id', :'second');
select pg_temp.as_service();
select pg_temp.t_ok((select count(*) = 1 from public.reports r where r.content_type = 'review' and r.content_id = pg_temp.rid(3)
  and r.reporter_id = pg_temp.uid(2) and r.reported_user_id = pg_temp.uid(3) and r.business_id = pg_temp.biz() and r.status = 'pending'
  and r.priority = 'normal' and r.snapshot->>'body' = 'bad review' and (r.snapshot->>'rating')::int = 1
  and r.snapshot->>'response' = 'thanks' and r.snapshot->>'business_id' = pg_temp.biz()::text and r.snapshot ? 'created_at'), 'b3 · fila, snapshot, business_id y prioridad normal');
select pg_temp.t_ok((select status = 'visible' from public.reviews where id = pg_temp.rid(3)), 'b4 · reportar NO oculta la reseña');
select pg_temp.as_user(pg_temp.uid(2));
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(2), 'spam')$q$, 'invalid_target', 'b5 · reseña propia');
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(7), 'spam')$q$, 'not_found', 'b6 · reseña oculta');
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(4), 'spam')$q$, 'not_found', 'b7 · autor que me bloqueó');
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(6), 'spam')$q$, 'not_found', 'b8 · autor que yo bloqueé');
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(99), 'spam')$q$, 'not_found', 'b9 · reseña inexistente');
select pg_temp.as_user(pg_temp.uid(7));
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(3), 'other')$q$, 'details_required', 'b10 · other sin detalle');
select pg_temp.as_service();
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(3), 'spam')$q$, 'permission denied', 'b11 · anónimo sin EXECUTE');
select pg_temp.as_service();
set local role authenticated;
select pg_temp.t_raises($q$select public.report_content('review', pg_temp.rid(3), 'spam')$q$, 'not_authenticated', 'b12 · sin usuario en el token');
select pg_temp.t_raises($q$select public.admin_hide_content('review', pg_temp.rid(3))$q$, 'forbidden', 'b13 · sin ser admin no se oculta');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(1));
select pg_temp.t_raises($q$select public.admin_hide_content('review', pg_temp.rid(3))$q$, 'forbidden', 'b14 · el dueño del local no puede ocultarla');
select pg_temp.t_raises($q$update public.reviews set status = 'hidden' where id = pg_temp.rid(3)$q$, 'permission denied', 'b15 · el dueño tampoco por UPDATE directo');
select pg_temp.as_service();
select pg_temp.as_user(pg_temp.uid(5));
select pg_temp.t_ok(public.admin_report_content_exists('review', pg_temp.rid(3)), 'b16 · exists reconoce la reseña');
select pg_temp.t_ok(not public.admin_report_content_exists('review', pg_temp.rid(99)), 'b17 · exists dice false si ya no está');
select public.admin_hide_content('review', pg_temp.rid(3), (select id from public.reports where content_type = 'review' and content_id = pg_temp.rid(3) limit 1));
select public.admin_resolve_report((select id from public.reports where content_type = 'review' and content_id = pg_temp.rid(3) limit 1), 'content_removed');
select pg_temp.as_service();
select pg_temp.t_ok((select status = 'hidden' from public.reviews where id = pg_temp.rid(3)), 'b18 · admin oculta: status = hidden');
select pg_temp.t_ok((select status = 'resolved' and resolution = 'content_removed' from public.reports where content_type = 'review' and content_id = pg_temp.rid(3) limit 1), 'b19 · el reporte queda resuelto');
select pg_temp.t_ok((select count(*) = 1 from public.security_logs where action = 'content_hidden' and target_type = 'review' and target_id = pg_temp.rid(3)), 'b20 · queda en security_logs');
select pg_temp.as_user(pg_temp.uid(5));
select public.admin_hide_content('review', pg_temp.rid(3), null, true);
select pg_temp.as_service();
select pg_temp.t_ok((select status = 'visible' from public.reviews where id = pg_temp.rid(3)), 'b21 · deshacer: vuelve a visible');
select pg_temp.six_types('b');
select pg_temp.t_ok((select count(*) = 3 from t_before b join pg_proc p on p.proname = b.proname and p.pronamespace = 'public'::regnamespace
  where p.proacl::text = b.acl and p.prosecdef), 'b22 · mismos grants y SECURITY DEFINER en las tres funciones');
SQL
echo "-- (c) idempotencia y rollback"
mig "$M"; mig "$R"
cat <<'SQL'
select pg_temp.t_ok((select count(*) = 3 from t_before b join pg_proc p on p.proname = b.proname and p.pronamespace = 'public'::regnamespace
  where p.proacl::text = b.acl and md5(regexp_replace(regexp_replace(pg_get_functiondef(p.oid), '--[^' || chr(10) || ']*', '', 'g'), '\s+', '', 'g')) = b.body),
  'c1 · tras el rollback las tres definiciones y grants son los de antes');
SQL
mig "$M"
cat <<'SQL'
select pg_temp.as_user(pg_temp.uid(7));
select pg_temp.t_ok(pg_temp.try_report(pg_temp.rid(3)) not like 'ERR%', 'c2 · 293 otra vez: vuelve a funcionar');
select pg_temp.as_service();
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
