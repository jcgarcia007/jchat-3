#!/usr/bin/env bash
# Prueba LOCAL de la migración 282 (seguridad L1-3). TODO dentro de UNA transacción que termina en ROLLBACK
# (258…281 se aplican dentro; la 282 dos veces, después su rollback y otra vez la 282). Solo contra el contenedor local.
#   bash supabase/scripts/test_282_local.sh   (PRE=1: sin la 282, para ver los agujeros)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/282_security_l1_presence_reports.sql"
R="$ROOT/supabase/rollbacks/282_security_l1_presence_reports_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=281'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
[ -n "${PRE:-}" ] || cat "$M" "$M" "$R"
cat <<'SQL'
create temp table t_rb on commit drop as select count(*) as n from pg_proc where proname in ('room_present_users','owner_business_reports');
SQL
[ -n "${PRE:-}" ] || cat "$M"
# Without 282 the two new functions do not exist: empty stand-ins let the rest of the checks run.
[ -z "${PRE:-}" ] || cat <<'SQL'
create function public.room_present_users(p_room uuid) returns table (id uuid, username text, display_name text, avatar_url text) language sql security definer as 'select null::uuid, null::text, null::text, null::text where false';
create function public.owner_business_reports(p_business uuid) returns table (id uuid, message_body text, room_id uuid) language sql security definer as 'select null::uuid, null::text, null::uuid where false';
SQL
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
create function pg_temp.err(q text, expected text, n text) returns void language plpgsql as $$
begin
  execute q;
  insert into t_out values (false, n || ' (no error)');
exception when others then
  insert into t_out values (sqlerrm like '%' || expected || '%' or sqlstate = expected, n || ' [' || sqlerrm || ']');
end $$;
-- ok only if the statement runs AND touches at least one row (an RLS-filtered update of 0 rows must not count as working)
create function pg_temp.noerr(q text, n text) returns void language plpgsql as $$
declare k bigint;
begin
  execute q;
  get diagnostics k = row_count;
  insert into t_out values (k > 0, n || case when k > 0 then '' else ' (0 rows)' end);
exception when others then
  insert into t_out values (false, n || ' [' || sqlerrm || ']');
end $$;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2820000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- fills {n} with the quoted uuid number n
create function pg_temp.q(s text) returns text language plpgsql as $$
declare m text;
begin
  for m in select (regexp_matches(s, '\{(\d+)\}', 'g'))[1] loop s := replace(s, '{' || m || '}', quote_literal(pg_temp.u(m::int))); end loop;
  return s;
end $$;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.svc() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('role', 'service_role', true);
end $$;
grant execute on all functions in schema pg_temp to public;


select pg_temp.chk((select n = 0 from t_rb), '0: the rollback removes the new functions');
select pg_temp.chk(coalesce((select bool_and(not has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute') and prosecdef)
  from pg_proc where proname in ('room_present_users','owner_business_reports') having count(*) = 2), false), '0: definer, authenticated only, never anon');
select pg_temp.chk((select not has_function_privilege('anon', oid, 'execute') and has_function_privilege('authenticated', oid, 'execute') from pg_proc where proname = 'match_report'), '0: match_report keeps its grants');

-- Room: 1 caller, 2 present, 3 blocked by 1, 4 blocks 1, 5 suspended, 6 owner of venue 500, 7 outsider, 8 banned, 9 expired, 10 incognito, 11 owner of venue 501
-- Match: 20 reporter, 21 swiped, 22 unrelated, 23 recent Match presence, 24 match, 25 liked the reporter, 26 passed the reporter, 27..: cap targets
-- Content: 30 private author (post/comment), 31 blocked the reporter, 32 public author
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u282' || n || '@example.com' from generate_series(1, 60) n;
insert into public.users (id, username) select pg_temp.u(n), 'u282_' || n from generate_series(1, 60) n on conflict (id) do nothing;
set local session_replication_role = replica;
update public.users set suspended_until = now() + interval '1 day' where id = pg_temp.u(5);
update public.users set is_incognito = true where id = pg_temp.u(10);
update public.users set is_private = true where id = pg_temp.u(30);
insert into public.businesses (id, owner_id, name, slug, status, is_active) values
  (pg_temp.u(500), pg_temp.u(6), 'Bar 282', 'bar-282', 'verified', true),
  (pg_temp.u(501), pg_temp.u(11), 'Other 282', 'other-282', 'verified', true);
insert into public.rooms (id, business_id, name, is_password_protected) values
  (pg_temp.u(600), pg_temp.u(500), 'main', false), (pg_temp.u(601), pg_temp.u(500), 'vip', true), (pg_temp.u(602), pg_temp.u(501), 'other', false);
insert into public.room_geo_presence (room_id, user_id, expires_at)
  select pg_temp.u(600), pg_temp.u(n), now() + interval '10 minutes' from unnest(array[1,2,3,4,5,8,10]) n;
insert into public.room_geo_presence (room_id, user_id, expires_at) values
  (pg_temp.u(600), pg_temp.u(9), now() - interval '1 minute'),
  (pg_temp.u(601), pg_temp.u(1), now() + interval '10 minutes'), (pg_temp.u(601), pg_temp.u(2), now() + interval '10 minutes'),
  (pg_temp.u(602), pg_temp.u(11), now() + interval '10 minutes');
insert into public.room_members (room_id, user_id, expires_at) values (pg_temp.u(601), pg_temp.u(2), now() + interval '1 day');
insert into public.bans (business_id, user_id) values (pg_temp.u(500), pg_temp.u(8));
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.u(1), pg_temp.u(3)), (pg_temp.u(4), pg_temp.u(1)), (pg_temp.u(31), pg_temp.u(20));

insert into public.match_swipes (business_id, swiper_id, target_id, action) values
  (pg_temp.u(500), pg_temp.u(20), pg_temp.u(21), 'pass'), (pg_temp.u(500), pg_temp.u(25), pg_temp.u(20), 'like'), (pg_temp.u(500), pg_temp.u(26), pg_temp.u(20), 'pass');
insert into public.matches (business_id, user_a, user_b) values (pg_temp.u(500), least(pg_temp.u(20), pg_temp.u(24)), greatest(pg_temp.u(20), pg_temp.u(24)));
insert into public.match_presence (user_id, business_id, last_seen_at, expires_at, active_since, method)
  select pg_temp.u(n), pg_temp.u(500), now() - interval '2 hours', now() - interval '1 hour', now() - interval '3 hours', 'qr' from unnest(array[20,23]) n;
insert into public.match_swipes (business_id, swiper_id, target_id, action) select pg_temp.u(500), pg_temp.u(20), pg_temp.u(n), 'like' from generate_series(40, 60) n;

insert into public.posts (id, user_id, caption) values (pg_temp.u(101), pg_temp.u(30), 'private'), (pg_temp.u(102), pg_temp.u(31), 'blocker'), (pg_temp.u(103), pg_temp.u(32), 'public');
insert into public.posts (id, user_id, caption, business_id) values (pg_temp.u(104), pg_temp.u(6), 'venue post', pg_temp.u(500));
insert into public.posts (id, user_id, caption, hidden_at) values (pg_temp.u(105), pg_temp.u(32), 'hidden', now());
insert into public.comments (id, post_id, user_id, body) values (pg_temp.u(201), pg_temp.u(101), pg_temp.u(30), 'private c'), (pg_temp.u(202), pg_temp.u(103), pg_temp.u(32), 'public c'),
  (pg_temp.u(203), pg_temp.u(103), pg_temp.u(31), 'blocker c');
insert into public.messages (id, room_id, user_id, body) values (pg_temp.u(301), pg_temp.u(600), pg_temp.u(2), 'hi from 2');
set local session_replication_role = origin;

-- ───── A: presentes
select pg_temp.login(1);
select pg_temp.chk((select array_agg(id order by id) = array[pg_temp.u(1), pg_temp.u(2)] from public.room_present_users(pg_temp.u(600))), 'A: inside -> me and the visible ones (no blocked either way, suspended, banned, expired, incognito)');
select pg_temp.chk((select id = pg_temp.u(1) and username is not null from public.room_present_users(pg_temp.u(600)) limit 1), 'A: caller first, with username');
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(601))), 'A: password room without membership -> nothing');
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(602))), 'A: room of another venue without presence -> nothing');
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(999))), 'A: unknown room -> same empty answer');
select pg_temp.login(2);
select pg_temp.chk((select count(*) = 2 from public.room_present_users(pg_temp.u(601))), 'A: password room with membership -> list');
select pg_temp.login(7);
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(600))), 'A: outside the room -> nothing');
select pg_temp.login(8);
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(600))), 'A: banned -> nothing');
select pg_temp.login(9);
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(600))), 'A: expired presence -> nothing');
select pg_temp.login(10);
select pg_temp.chk((select bool_or(id = pg_temp.u(10)) from public.room_present_users(pg_temp.u(600))), 'A: an incognito user still sees themself');
select pg_temp.login(11);
select pg_temp.chk((select count(*) = 0 from public.room_present_users(pg_temp.u(600))), 'A: owner of another venue -> nothing');
select pg_temp.login(6);
select pg_temp.chk((select count(*) >= 3 from public.room_present_users(pg_temp.u(600))), 'A: venue owner passes as today');
select set_config('request.jwt.claims', '{"role":"anon"}', true), set_config('role', 'anon', true);
select pg_temp.err(pg_temp.q('select * from public.room_present_users({600})'), '42501', 'A: anon cannot execute');
reset role;

-- ───── B: reportes de Match
create function pg_temp.mr(t int, reason text, biz int default 500) returns text language sql as $$
  select format('select public.match_report(%L, %L, %L, %L)', pg_temp.u(biz), pg_temp.u(t), reason, 'detail') $$;
grant execute on all functions in schema pg_temp to public;
create temp table t_n on commit drop as select 0::bigint as r, 0::bigint as n where false;
grant all on t_n to public;
create function pg_temp.snap() returns void language sql security definer as $$
  delete from t_n; insert into t_n select (select count(*) from public.reports where reporter_id = pg_temp.u(20)),
    (select count(*) from public.notifications where user_id = pg_temp.u(6) and type = 'work_alert') $$;
create function pg_temp.same() returns boolean language sql security definer as $$
  select t.r = (select count(*) from public.reports where reporter_id = pg_temp.u(20))
     and t.n = (select count(*) from public.notifications where user_id = pg_temp.u(6) and type = 'work_alert') from t_n t $$;
grant execute on all functions in schema pg_temp to public;

select pg_temp.login(20);
select pg_temp.noerr(pg_temp.mr(21, 'harassment'), 'B: report of someone I swiped');
select pg_temp.noerr(pg_temp.mr(24, 'scam'), 'B: report of a match');
select pg_temp.noerr(pg_temp.mr(25, 'explicit'), 'B: report of someone who liked me');
select pg_temp.noerr(pg_temp.mr(23, 'minor'), 'B: both in the venue Match in the last 24 h');
select pg_temp.err(pg_temp.mr(22, 'harassment'), 'invalid_target', 'B: unrelated person rejected');
select pg_temp.err(pg_temp.mr(26, 'harassment'), 'invalid_target', 'B: a pass towards me is not a relation');
select pg_temp.err(pg_temp.mr(21, 'scam', 501), 'invalid_target', 'B: another venue rejected');
select pg_temp.err(pg_temp.mr(20, 'other'), 'invalid_target', 'B: myself');
select pg_temp.snap();
select pg_temp.chk((select public.match_report(pg_temp.u(500), pg_temp.u(21), 'harassment') is not null), 'B: a repeat answers success');
select pg_temp.chk((select public.match_report(pg_temp.u(500), pg_temp.u(23), 'minor') is not null), 'B: a repeated minor answers success');
select pg_temp.chk(pg_temp.same(), 'B: repeats create no row and no alert');
reset role; select set_config('request.jwt.claims', '', true);
update public.reports set status = 'resolved' where reporter_id = pg_temp.u(20) and reported_user_id in (pg_temp.u(21), pg_temp.u(23));
select pg_temp.login(20);
select pg_temp.snap();
select public.match_report(pg_temp.u(500), pg_temp.u(23), 'minor');
select pg_temp.chk(pg_temp.same(), 'B: minor again the same day, even once resolved -> no second urgent alert');
select public.match_report(pg_temp.u(500), pg_temp.u(21), 'harassment');
select pg_temp.chk(not pg_temp.same(), 'B: a resolved non-urgent report can be filed again');
-- 5 rows so far; fill up to 20
select count(public.match_report(pg_temp.u(500), pg_temp.u(n), 'other')) from generate_series(40, 54) n;
select pg_temp.err(pg_temp.mr(55, 'other'), 'report_limit', 'B: the 21st report of the day is refused');
select pg_temp.noerr(pg_temp.mr(40, 'other'), 'B: at the limit, a repeat still answers success');
reset role; select set_config('request.jwt.claims', '', true);
select pg_temp.chk((select count(*) = 20 from public.reports where reporter_id = pg_temp.u(20)), 'B: 20 rows in the day');
select pg_temp.login(20);
select pg_temp.err(pg_temp.q('select public.report_content(''post'', {103}, ''spam'')'), 'report_limit', 'B: report_content shares the same daily limit');
reset role; select set_config('request.jwt.claims', '', true);
update public.reports set created_at = now() - interval '2 days' where reporter_id = pg_temp.u(20);

-- ───── C: report_content solo sobre lo visible
select pg_temp.login(20);
select pg_temp.err(pg_temp.q('select public.report_content(''post'', {101}, ''spam'')'), 'not_found', 'C: post of a private account I do not follow');
select pg_temp.err(pg_temp.q('select public.report_content(''post'', {102}, ''spam'')'), 'not_found', 'C: post of someone who blocked me');
select pg_temp.err(pg_temp.q('select public.report_content(''post'', {105}, ''spam'')'), 'not_found', 'C: hidden post');
select pg_temp.err(pg_temp.q('select public.report_content(''comment'', {201}, ''spam'')'), 'not_found', 'C: comment on a private post');
select pg_temp.err(pg_temp.q('select public.report_content(''comment'', {203}, ''spam'')'), 'not_found', 'C: comment of someone who blocked me');
select pg_temp.err(pg_temp.q('select public.report_content(''user'', {31}, ''spam'')'), 'not_found', 'C: user who blocked me (no DM)');
select pg_temp.err(pg_temp.q('select public.report_content(''message'', {301}, ''spam'')'), 'not_found', 'C: message of a room I am not in');
select pg_temp.noerr(pg_temp.q('select public.report_content(''post'', {103}, ''spam'')'), 'C: public post');
select pg_temp.noerr(pg_temp.q('select public.report_content(''post'', {104}, ''spam'')'), 'C: venue post');
select pg_temp.noerr(pg_temp.q('select public.report_content(''comment'', {202}, ''spam'')'), 'C: public comment');
select pg_temp.noerr(pg_temp.q('select public.report_content(''user'', {30}, ''spam'')'), 'C: private account profile (its card is public)');
reset role;
set local session_replication_role = replica;
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.u(900), least(pg_temp.u(20), pg_temp.u(31)), greatest(pg_temp.u(20), pg_temp.u(31)));
insert into public.follows (follower_id, following_id) values (pg_temp.u(20), pg_temp.u(30));
set local session_replication_role = origin;
select pg_temp.login(20);
select pg_temp.noerr(pg_temp.q('select public.report_content(''user'', {31}, ''harassment'')'), 'C: a harasser who blocked me can still be reported when we share a DM');
select pg_temp.noerr(pg_temp.q('select public.report_content(''post'', {101}, ''spam'')'), 'C: private post once I follow');
select pg_temp.noerr(pg_temp.q('select public.report_content(''comment'', {201}, ''spam'')'), 'C: private comment once I follow');

-- ───── C: business_id lo pone el servidor
select pg_temp.login(7);
select pg_temp.noerr(pg_temp.q('insert into public.reports (reporter_id, reported_user_id, content_type, reason, business_id) values ({7}, {2}, ''user'', ''spam'', {500})'), 'C: direct insert still allowed');
select pg_temp.noerr(pg_temp.q('insert into public.reports (reporter_id, content_type, content_id, reason, business_id) values ({7}, ''post'', {104}, ''spam'', {501})'), 'C: direct insert on a venue post');
select pg_temp.noerr(pg_temp.q('insert into public.reports (reporter_id, content_type, content_id, reason, business_id) values ({7}, ''message'', {301}, ''spam'', {501})'), 'C: direct insert on a message I cannot read');
select pg_temp.noerr(pg_temp.q('insert into public.reports (reporter_id, reported_user_id, content_type, reason) values ({7}, {2}, ''user'', ''child_safety'')'), 'C: first urgent direct insert');
select pg_temp.err(pg_temp.q('insert into public.reports (reporter_id, reported_user_id, content_type, reason) values ({7}, {2}, ''user'', ''minor'')'), 'report_limit', 'C: second urgent about the same person the same day refused');
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.q('insert into public.reports (reporter_id, content_type, content_id, reason, business_id) values ({1}, ''message'', {301}, ''harassment: my phone is 555'', {501})'), 'C: direct insert on a message I can read');
select pg_temp.noerr(pg_temp.q('select public.report_content(''message'', {301}, ''hate'', ''secret detail'')'), 'C: report_content on a message I can read');
reset role; select set_config('request.jwt.claims', '', true);
select pg_temp.chk((select business_id is null from public.reports where reporter_id = pg_temp.u(7) and reason = 'spam' and content_type = 'user'), 'C: false business_id on a user report is ignored');
select pg_temp.chk((select business_id = pg_temp.u(500) from public.reports where reporter_id = pg_temp.u(7) and content_type = 'post'), 'C: post -> its venue');
select pg_temp.chk((select business_id is null from public.reports where reporter_id = pg_temp.u(7) and content_type = 'message'), 'C: unreadable message -> no venue');
select pg_temp.chk((select bool_and(business_id = pg_temp.u(500)) from public.reports where reporter_id = pg_temp.u(1) and content_type = 'message'), 'C: readable message -> its room venue');

-- ───── C: vista del dueño
select pg_temp.login(6);
create temp table t_own on commit drop as select to_jsonb(o) as j from public.owner_business_reports(pg_temp.u(500)) o;
select pg_temp.chk((select count(*) > 0 from t_own), 'C: the owner gets the venue reports');
select pg_temp.chk((select bool_and(not j ?| array['reporter_id','admin_note','resolution','resolved_by','snapshot','evidence','details','reason']) from t_own), 'C: no sensitive column');
select pg_temp.chk((select bool_and(j::text !~ '555|secret detail|detail') from t_own), 'C: no free text of the reporter');
select pg_temp.chk((select bool_or(j->>'message_body' = 'hi from 2' and j->>'room_id' = pg_temp.u(600)::text) from t_own), 'C: the reported message and room');
select pg_temp.chk((select count(*) = (select count(*) from public.reports where business_id = pg_temp.u(500)) from t_own), 'C: the existing owner policy still works');
select pg_temp.login(11);
select pg_temp.chk((select count(*) = 0 from public.owner_business_reports(pg_temp.u(500))), 'C: another venue owner gets nothing');
select pg_temp.login(1);
select pg_temp.chk((select count(*) = 0 from public.owner_business_reports(pg_temp.u(500))), 'C: a customer gets nothing');
reset role;

select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR:|FATAL|psql:" | head -30
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR:')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
