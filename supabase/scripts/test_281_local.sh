#!/usr/bin/env bash
# Prueba LOCAL de la migración 281 (seguridad L1-2). TODO dentro de UNA transacción que termina en ROLLBACK
# (258…280 se aplican dentro; la 281 dos veces, después su rollback y otra vez la 280). Solo contra el contenedor local.
#   bash supabase/scripts/test_281_local.sh   (PRE=1: sin la 281, para ver los agujeros)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M="$ROOT/supabase/migrations/281_security_l1_media_blocks.sql"
R="$ROOT/supabase/rollbacks/281_security_l1_media_blocks_rollback.sql"

TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=280'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
[ -n "${PRE:-}" ] || cat "$M" "$M" "$R"
cat <<'SQL'
create temp table t_rb on commit drop as select count(*) as n from pg_policies where policyname like 'l1 referenced%' or policyname in ('l1 visible post insert','l1 hide blocked');
SQL
[ -n "${PRE:-}" ] || cat "$M"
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
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2810000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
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

select pg_temp.chk((select n = 0 from t_rb), '0: the rollback removes every policy of 281');
select pg_temp.chk((select count(*) = 7 from pg_policies where (policyname like 'l1 referenced%' or policyname in ('l1 visible post insert','l1 hide blocked')) and permissive = 'RESTRICTIVE'), '0: 7 restrictive policies after rollback + reapply');
select pg_temp.chk(not coalesce((select has_function_privilege('anon', oid, 'execute') from pg_proc where proname = 'media_path_referenced'), true), '0: anon cannot call the helper');

-- 1 = A, 2 = B (blocked by A), 3 = C (no block), 4 = P (private account), 5 = follower of P, 6 = venue owner
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u281' || n || '@example.com' from generate_series(1, 6) n;
insert into public.users (id, username) select pg_temp.u(n), 'u281_' || n from generate_series(1, 6) n on conflict (id) do nothing;
set local session_replication_role = replica;
update public.users set privacy_settings = coalesce(privacy_settings, '{}'::jsonb) || '{"privateAccount": true, "whoSeesMyPosts": "followers"}'::jsonb where id = pg_temp.u(4);
insert into public.follows (follower_id, following_id) values (pg_temp.u(5), pg_temp.u(4));
insert into public.businesses (id, owner_id, name, slug, status, is_active) values (pg_temp.u(500), pg_temp.u(6), 'Bar 281', 'bar-281', 'verified', true);
insert into public.posts (id, user_id, caption) values (pg_temp.u(101), pg_temp.u(1), 'a'), (pg_temp.u(102), pg_temp.u(2), 'b'), (pg_temp.u(103), pg_temp.u(3), 'c'), (pg_temp.u(104), pg_temp.u(4), 'p');
insert into public.posts (id, user_id, caption, business_id) values (pg_temp.u(106), pg_temp.u(6), 'venue', pg_temp.u(500));
insert into public.posts (id, user_id, caption, hidden_at) values (pg_temp.u(107), pg_temp.u(3), 'hidden', now());
-- old comments and likes of B on A's and C's posts, before the block
insert into public.comments (post_id, user_id, body) values (pg_temp.u(101), pg_temp.u(2), 'old from B'), (pg_temp.u(103), pg_temp.u(2), 'old from B on C');
insert into public.post_likes (post_id, user_id) values (pg_temp.u(101), pg_temp.u(2)), (pg_temp.u(106), pg_temp.u(2));
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.u(1), pg_temp.u(2)), (pg_temp.u(6), pg_temp.u(2));
insert into public.dm_conversations (id, user_a, user_b) values (pg_temp.u(900), least(pg_temp.u(1), pg_temp.u(3)), greatest(pg_temp.u(1), pg_temp.u(3)));
set local session_replication_role = origin;
select set_config('storage.allow_delete_query', 'true', true);

create function pg_temp.mp(f text) returns text language sql as $$ select pg_temp.u(1) || '/' || f $$;
create function pg_temp.dm(f text) returns text language sql as $$ select pg_temp.u(900) || '/' || pg_temp.u(1) || '/' || f $$;
create function pg_temp.up(b text, n text) returns text language sql as $$ select format('insert into storage.objects (bucket_id, name, owner, owner_id) values (%L, %L, %L, %L)', b, n, auth.uid(), auth.uid()::text) $$;
create function pg_temp.rm(b text, n text) returns text language sql as $$ select format('delete from storage.objects where bucket_id = %L and name = %L', b, n) $$;
create function pg_temp.n(q text) returns bigint language plpgsql as $$ declare k bigint; begin execute q; get diagnostics k = row_count; return k; end $$;
grant execute on all functions in schema pg_temp to public;

-- ───────── A. Match ─────────
select pg_temp.login(1);
select pg_temp.noerr(pg_temp.up('match-photos', pg_temp.mp('one.webp')), 'match: upload');
select pg_temp.noerr(format('insert into public.match_photos (user_id, path, status) values (%L, %L, ''pending'')', pg_temp.u(1), pg_temp.mp('one.webp')), 'match: row');
select pg_temp.chk(pg_temp.n(pg_temp.rm('match-photos', pg_temp.mp('one.webp'))) = 0, 'match: object NOT deletable while the row is pending');
reset role;
select set_config('request.jwt.claims', '', true);
update public.match_photos set status = 'approved', moderated_at = now() where path = pg_temp.mp('one.webp');
select pg_temp.login(1);
select pg_temp.chk(pg_temp.n(pg_temp.rm('match-photos', pg_temp.mp('one.webp'))) = 0, 'match: approved object NOT deletable by its owner');
-- even if the object is gone (server removed it), the path cannot be filled again
reset role;
select pg_temp.svc();
select pg_temp.chk(pg_temp.n(pg_temp.rm('match-photos', pg_temp.mp('one.webp'))) = 1, 'service_role: removes a referenced object (moderation / admin / delete-account)');
reset role;
select pg_temp.login(1);
select pg_temp.err(pg_temp.up('match-photos', pg_temp.mp('one.webp')), 'row-level security', 'match: re-upload on an approved path refused');
select pg_temp.noerr(pg_temp.up('match-photos', pg_temp.mp('two.webp')), 'match: a new path uploads');
select pg_temp.err(format('insert into storage.objects (bucket_id, name, owner, owner_id) values (''match-photos'', %L, %L, %L) on conflict (bucket_id, name) do update set updated_at = now()', pg_temp.mp('one.webp'), pg_temp.u(1), pg_temp.u(1)::text), 'row-level security', 'match: upsert on a referenced path refused');
select pg_temp.chk(pg_temp.n(format('update storage.objects set name = %L where bucket_id = ''match-photos'' and name = %L', pg_temp.mp('one.webp'), pg_temp.mp('two.webp'))) = 0, 'match: move onto a referenced path does nothing');
-- the app's delete flow: row first, then object
select pg_temp.noerr(format('insert into public.match_photos (user_id, path, status) values (%L, %L, ''pending'')', pg_temp.u(1), pg_temp.mp('two.webp')), 'match: second row');
select pg_temp.noerr(format('delete from public.match_photos where path = %L', pg_temp.mp('two.webp')), 'match app delete: row');
select pg_temp.noerr(pg_temp.rm('match-photos', pg_temp.mp('two.webp')), 'match app delete: then the object');
select pg_temp.noerr(pg_temp.up('match-photos', pg_temp.mp('orphan.webp')), 'match: upload without row (insert-failure path)');
select pg_temp.noerr(pg_temp.rm('match-photos', pg_temp.mp('orphan.webp')), 'match: cleanup of an object without row');

-- ───────── A. DM ─────────
select pg_temp.noerr(pg_temp.up('dm-media', pg_temp.dm('p.jpg')), 'dm: photo upload');
select pg_temp.noerr(pg_temp.up('dm-media', pg_temp.dm('v.m4a')), 'dm: voice upload');
select pg_temp.noerr(format('insert into public.dm_messages (conversation_id, sender_id, media_url) values (%L, %L, %L)', pg_temp.u(900), pg_temp.u(1), pg_temp.dm('p.jpg')), 'dm: message with photo');
select pg_temp.noerr(format('insert into public.dm_messages (conversation_id, sender_id, voice_url) values (%L, %L, %L)', pg_temp.u(900), pg_temp.u(1), pg_temp.dm('v.m4a')), 'dm: message with voice');
select pg_temp.chk(pg_temp.n(pg_temp.rm('dm-media', pg_temp.dm('p.jpg'))) = 0, 'dm: sent photo NOT deletable');
select pg_temp.chk(pg_temp.n(pg_temp.rm('dm-media', pg_temp.dm('v.m4a'))) = 0, 'dm: sent voice note NOT deletable');
reset role;
select pg_temp.svc();
select pg_temp.chk(pg_temp.n(pg_temp.rm('dm-media', pg_temp.dm('p.jpg'))) = 1, 'service_role: removes a DM photo');
select pg_temp.noerr(format('insert into storage.objects (bucket_id, name) values (''dm-media'', %L)', pg_temp.dm('p.jpg')), 'service_role: uploads on a referenced path');
select pg_temp.chk(pg_temp.n(pg_temp.rm('dm-media', pg_temp.dm('p.jpg'))) = 1, 'service_role: removes it again');
reset role;
select pg_temp.login(1);
select pg_temp.err(pg_temp.up('dm-media', pg_temp.dm('p.jpg')), 'row-level security', 'dm: re-upload on a sent path refused');
select pg_temp.noerr(pg_temp.up('avatars', pg_temp.u(1) || '/x.jpg'), 'other buckets: untouched (upload)');
reset role;

-- ───────── B. blocks ─────────
create function pg_temp.c(p int, who int) returns text language sql as $$ select format('insert into public.comments (post_id, user_id, body) values (%L, %L, ''hi'') returning id', pg_temp.u(p), pg_temp.u(who)) $$;
create function pg_temp.l(p int, who int) returns text language sql as $$ select format('insert into public.post_likes (post_id, user_id) values (%L, %L)', pg_temp.u(p), pg_temp.u(who)) $$;
grant execute on all functions in schema pg_temp to public;
select pg_temp.login(2);
select pg_temp.err(q, 'row-level security', 'B (blocked): ' || n) from (values
  (pg_temp.c(101, 2), 'cannot comment on A'), (pg_temp.l(104, 2), 'cannot like a private post it does not see'),
  (pg_temp.c(106, 2), 'cannot comment on the venue post of a blocker'), (pg_temp.c(107, 2), 'cannot comment on a hidden post')) v(q, n);
select pg_temp.err(replace(pg_temp.c(101, 2), ' returning id', ''), 'row-level security', 'B (blocked): plain REST insert without return is refused too');
reset role;
delete from public.post_likes where user_id = pg_temp.u(2) and post_id = pg_temp.u(101);
select pg_temp.login(2);
select pg_temp.err(pg_temp.l(101, 2), 'row-level security', 'B (blocked): cannot like A');
reset role;
insert into public.post_likes (post_id, user_id) values (pg_temp.u(101), pg_temp.u(2)) on conflict do nothing;
select pg_temp.login(1);
select pg_temp.err(pg_temp.c(102, 1), 'row-level security', 'A (blocker): cannot comment on B');
select pg_temp.err(pg_temp.l(102, 1), 'row-level security', 'A (blocker): cannot like B');
select pg_temp.chk((select count(*) = 0 from public.comments where post_id = pg_temp.u(101) and user_id = pg_temp.u(2)), 'A does not see B''s old comment on A''s post');
select pg_temp.chk((select count(*) = 0 from public.comments where post_id = pg_temp.u(103) and user_id = pg_temp.u(2)), 'A does not see B''s old comment on C''s post');
select pg_temp.chk((select count(*) = 0 from public.post_likes where user_id = pg_temp.u(2)), 'A does not see B''s likes');
select pg_temp.noerr(pg_temp.c(101, 1), 'A comments on own post');
reset role;
select pg_temp.login(3);
select pg_temp.noerr(pg_temp.c(101, 3), 'C comments on A');
select pg_temp.noerr(pg_temp.l(101, 3), 'C likes A');
select pg_temp.noerr(pg_temp.c(106, 3), 'C comments on the venue post');
select pg_temp.noerr(pg_temp.l(106, 3), 'C likes the venue post');
select pg_temp.chk((select count(*) = 1 from public.comments where post_id = pg_temp.u(101) and user_id = pg_temp.u(2)), 'C still sees B''s old comment');
select pg_temp.chk((select count(*) = 2 from public.post_likes where post_id = pg_temp.u(101)), 'C counts both likes on A''s post');
select pg_temp.err(pg_temp.c(104, 3), 'row-level security', 'private account: a non-follower cannot comment');
select pg_temp.err(pg_temp.l(104, 3), 'row-level security', 'private account: a non-follower cannot like');
select pg_temp.chk((select like_count = 2 and comment_count = 1 from public.megaphone_feed() where id = pg_temp.u(106)), 'counters (megaphone_feed) for C: B''s like + C''s like, C''s comment');
select pg_temp.chk(pg_temp.n(format('delete from public.post_likes where post_id = %L and user_id = %L', pg_temp.u(101), pg_temp.u(3))) = 1, 'C unlikes');
reset role;
select pg_temp.login(5);
select pg_temp.noerr(pg_temp.c(104, 5), 'follower comments on the private account');
select pg_temp.noerr(pg_temp.l(104, 5), 'follower likes the private account');
reset role;
select pg_temp.login(6);
select pg_temp.chk((select like_count = 1 and comment_count = 1 from public.megaphone_feed() where id = pg_temp.u(106)), 'counters (megaphone_feed) for the blocker: B''s like not counted');
select pg_temp.chk((select count(*) = 1 from public.post_likes where post_id = pg_temp.u(106)), 'counters (direct count) for the blocker agree');
reset role;
select pg_temp.login(2);
reset role;
select pg_temp.chk((select count(*) = 2 from public.comments where user_id = pg_temp.u(2)), 'nothing was deleted');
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
