#!/usr/bin/env bash
# Prueba LOCAL de supabase/scripts/review_seed.sql y review_unseed.sql. Todo dentro de UNA transacción que termina en ROLLBACK (la migración 262 se aplica
# dentro también). Solo contra el contenedor local.   bash supabase/scripts/test_review_seed_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

{
printf '\\set ON_ERROR_STOP on\nbegin;\n'
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-8][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=288'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
grant execute on function pg_temp.chk(boolean, text) to public;

-- fixtures: the 5 real accounts, the Demo Lounge, its room, the games and a few interests (a bare local DB has none of them)
insert into auth.users (id, instance_id, aud, role, email)
select ('f0000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rs' || n || '@example.invalid' from generate_series(1, 5) n;
insert into public.users (id, username)
select ('f0000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, (array['jchatreview','jchatreview2','test','test1','test002'])[n] from generate_series(1, 5) n
on conflict (id) do update set username = excluded.username;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng) values ('f1000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'JChat Demo Lounge', 'jchat-demo-lounge-y7of', 26.0872319, -80.2303233);
set local session_replication_role = origin;
insert into public.rooms (id, business_id, name, is_main) values ('f1000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000001', 'Main Room', true);
insert into public.games (key, name_es, name_en) select k, k, k from unnest(array['match','truth_or_dare']) k where not exists (select 1 from public.games g where g.key = k);
insert into public.interests (key, name_es, name_en)
select k, k, k from unnest(array['music','coffee','movies','food','travel','gaming','nature','books','karaoke','dancing','wine']) k on conflict do nothing;
insert into public.menu_categories (id, business_id, name) values ('f1000000-0000-4000-8000-0000000000c1', 'f1000000-0000-4000-8000-000000000001', 'Food');
insert into public.menu_items (category_id, business_id, name, price_cents) select 'f1000000-0000-4000-8000-0000000000c1', 'f1000000-0000-4000-8000-000000000001', 'Item ' || n, 500 from generate_series(1, 4) n;

SQL
cat "$ROOT/supabase/scripts/review_seed.sql"   # a first run only to have the people in the base ...
cat <<'SQL'
-- ... and now the state production is in on 7-dec: presences expired on 28-nov, offers expired on 6-dec, no recent messages, no Match presence (match_wipe_expired
-- ran), the 4 approved match_photos rows already there, @jchatreview2 with no Match profile, no photo and no interests, review mode expired.
update public.room_geo_presence set expires_at = '2026-11-28', last_seen_at = '2026-11-28' where user_id::text like 'd4000000-%';
update public.offers set expires_at = '2026-12-06' where id::text like 'd4000000-%';
update public.messages set created_at = now() - interval '3 days' where id::text like 'd4000000-%';
delete from public.game_optins where user_id::text like 'd4000000-%';
delete from public.match_presence where user_id::text like 'd4000000-%';
delete from public.match_photos where id = 'd4000000-0000-4000-8000-000000000699';
delete from public.user_interests where user_id = 'f0000000-0000-4000-8000-000000000002';
delete from public.match_profiles where user_id = 'f0000000-0000-4000-8000-000000000002';
update public.review_mode set enabled_until = '2026-12-06' where id;
select pg_temp.chk((select count(*) from public.room_geo_presence where user_id::text like 'd4000000-%' and expires_at > now()) = 0, 'A: production state reproduced: presences expired');
select pg_temp.chk((select count(*) from public.offers where id::text like 'd4000000-%' and expires_at > now()) = 0, 'A: production state reproduced: offers expired');
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%' and created_at > now() - interval '24 hours') = 0, 'A: production state reproduced: no messages in the last 24 h');
select pg_temp.chk((select count(*) from public.match_photos where id::text like 'd4000000-%') = 4, 'A: production state reproduced: the 4 approved match_photos rows exist');
select pg_temp.chk((select count(*) from public.match_profiles where user_id = 'f0000000-0000-4000-8000-000000000002') = 0, 'A: production state reproduced: reviewer 2 without a Match profile');
SQL
cat "$ROOT/supabase/scripts/review_seed.sql"   # run 1 on the production state
cat "$ROOT/supabase/scripts/review_seed.sql"   # run 2: idempotent
cat "$ROOT/supabase/scripts/review_seed_reviewer2.sql"   # the standalone block, a third time
cat <<'SQL'
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%' and created_at > now() - interval '24 hours') = 3, 'A: the seed RENEWS the 3 messages when repeated');
select pg_temp.chk((select count(*) from public.offers where id::text like 'd4000000-%' and is_active and expires_at > now() + interval '29 days') = 2, 'A: the seed renews the 2 offers (30 days)');
select pg_temp.chk((select count(*) from public.room_geo_presence where user_id::text like 'd4000000-%' and expires_at > now() + interval '13 days') = 4, 'A: the seed renews the 4 presences (14 days)');
select pg_temp.chk((select count(*) from public.match_presence where user_id::text like 'd4000000-%' and expires_at > now() + interval '13 days' and active_since is not null) = 4, 'A: the seed renews Match presence of the 4 people');
select pg_temp.chk((select count(*) from public.game_optins where user_id::text like 'd4000000-%' and game_key = 'match') = 4, 'A: the seed renews the 4 Match opt-ins');
select pg_temp.chk((select count(*) from public.review_group_members where note = 'review-seed') = 5, '5 real accounts in the group');
select pg_temp.chk((select count(*) from public.review_group_members where kind = 'reviewer') = 2, '2 reviewers, 3 qa real + 4 fictional');
select pg_temp.chk((select count(*) from public.review_group_members where kind = 'qa') = 7, 'qa = 3 real + 4 fictional');
select pg_temp.chk((select count(*) from public.review_group_businesses where status = 'active') = 1, 'the venue is in the group');
select pg_temp.chk((select count(*) from public.users where is_test and id::text like 'd4000000-%') = 4, '4 fictional people with is_test');
select pg_temp.chk((select count(*) from public.business_games where enabled and business_id = 'f1000000-0000-4000-8000-000000000001') = 2, 'Match and Truth or Dare on');
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%') = 3, '3 messages (not duplicated by the second run)');
select pg_temp.chk((select count(*) from public.offers where id::text like 'd4000000-%' and is_active) = 2, '2 offers');
select pg_temp.chk((select count(*) from public.menu_items where business_id = 'f1000000-0000-4000-8000-000000000001') = 6, 'menu completed to 6 items');
select pg_temp.chk((select count(*) from public.room_geo_presence where user_id::text like 'd4000000-%') = 4, 'presence for the 4 people');
select pg_temp.chk((select count(*) from public.match_presence where user_id::text like 'd4000000-%' and active_since is not null) = 4, 'match presence for the 4 people');
select pg_temp.chk((select count(*) from public.match_photos where id::text like 'd4000000-%' and status = 'approved') = 5, '5 approved placeholder photos (4 people + reviewer 2)');
select pg_temp.chk((select count(*) from public.match_photos where user_id = 'f0000000-0000-4000-8000-000000000002') = 1, 'reviewer 2: exactly one photo after 3 runs');
select pg_temp.chk((select count(*) from public.user_interests where user_id = 'f0000000-0000-4000-8000-000000000002') = 2, 'reviewer 2: 2 interests');
-- deckGate (utils/matchProfileState.ts) on the DB data: gender + seeking + a photo + an APPROVED photo => state complete => no gate
select pg_temp.chk((select mp.gender is not null and mp.seeking is not null
                      and exists (select 1 from public.match_photos ph where ph.user_id = mp.user_id)
                      and exists (select 1 from public.match_photos ph where ph.user_id = mp.user_id and ph.status = 'approved')
                    from public.match_profiles mp where mp.user_id = 'f0000000-0000-4000-8000-000000000002'), 'reviewer 2: Match profile complete (deckGate = null)');
select pg_temp.chk((select count(*) from public.match_profiles where user_id = 'f0000000-0000-4000-8000-000000000002') = 1, 'reviewer 2 has a match profile');
select pg_temp.chk((select count(*) from public.review_bypass_log) = 0, 'the seed writes no bypass log');
select pg_temp.chk(not public.review_mode_active(), 'the seed does NOT turn the switch on');
-- real people never match a fictional person: a user outside the group is not in the group
select pg_temp.chk(not public.review_is_member('f0000000-0000-4000-8000-0000000000ff'), 'an unknown user is not in the group');

-- ═════════ PART B: what the notes promise, with the app's own calls, as @jchatreview2 (fixtures: 18+, plus an outsider outside the group) ═════════
update public.users set age_confirmed_at = now(), birth_year = 1990 where id = 'f0000000-0000-4000-8000-000000000002';
insert into auth.users (id, instance_id, aud, role, email) values ('f0000000-0000-4000-8000-000000000006', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'outsider@example.invalid');
insert into public.users (id, username, age_confirmed_at, birth_year) values ('f0000000-0000-4000-8000-000000000006', 'outsider', now(), 1990)
on conflict (id) do update set username = excluded.username, age_confirmed_at = excluded.age_confirmed_at;

-- review mode OFF (as in production today): nothing opens
select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select pg_temp.chk((select count(*) from public.businesses where id = 'f1000000-0000-4000-8000-000000000001') = 0, 'B1 mode off: the venue is invisible even to @jchatreview2');
select pg_temp.chk(not public.review_join_room('f1000000-0000-4000-8000-000000000002'), 'B1 mode off: review_join_room refuses');
reset role;

-- review mode ON
update public.review_mode set enabled_until = now() + interval '30 days' where id;

select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select pg_temp.chk((select count(*) from public.businesses where id = 'f1000000-0000-4000-8000-000000000001') = 0, 'B1 mode on: a user outside the group still does not see the venue');
select pg_temp.chk(not public.review_join_room('f1000000-0000-4000-8000-000000000002'), 'B1 mode on: a user outside the group cannot enter');
select pg_temp.chk(not (select access_granted from public.check_geofence_and_join_room('f1000000-0000-4000-8000-000000000002', 26.0872319, -80.2303233)), 'B1 mode on: not even standing at the venue gets an outsider in');
reset role;

select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select pg_temp.chk((select count(*) from public.businesses where id = 'f1000000-0000-4000-8000-000000000001') = 1, 'B1: @jchatreview2 sees the venue from anywhere (Map / Nearby read businesses)');
select pg_temp.chk('f1000000-0000-4000-8000-000000000001' in (select public.review_bypass_businesses()), 'B1: review_bypass_businesses lists the venue (the app does not block "Enter chat" on distance)');
select pg_temp.chk((select count(*) from public.room_present_users('f1000000-0000-4000-8000-000000000002')) = 0, 'B2: BEFORE entering the chat the list is empty (can_access_room needs his own presence)');
select pg_temp.chk((select people from public.venue_people_counts(array['f1000000-0000-4000-8000-000000000001']::uuid[])) = 4, 'B3: BEFORE entering, map and card count = 4 (the four fictional people)');
select pg_temp.chk((select count(*) from public.menu_items where business_id = 'f1000000-0000-4000-8000-000000000001' and is_published and is_available) = 6, 'B7: menu is readable BEFORE entering the chat too (6 products)');
select pg_temp.chk((select count(*) from public.offers where business_id = 'f1000000-0000-4000-8000-000000000001' and is_active and (expires_at is null or expires_at > now())) = 2, 'B7: offers are readable BEFORE entering the chat too (2)');
select pg_temp.chk((select count(*) from public.messages where room_id = 'f1000000-0000-4000-8000-000000000002') = 0, 'B4: BEFORE entering the chat no message is readable (the room needs his presence)');
-- location denied: review_join_room; location allowed from far away (0,0): check_geofence_and_join_room; both end in the same presence
select pg_temp.chk((select access_granted and reason = 'review_bypass' from public.check_geofence_and_join_room('f1000000-0000-4000-8000-000000000002', 0::float8, 0::float8)), 'B1: entering from 0,0 (thousands of km away) works: reason review_bypass');
select pg_temp.chk(public.review_join_room('f1000000-0000-4000-8000-000000000002'), 'B1: entering with location denied works (review_join_room)');
select pg_temp.chk(public.can_access_room('f1000000-0000-4000-8000-000000000002'), 'B1: can_access_room is true once inside');
select pg_temp.chk((select count(*) from public.room_present_users('f1000000-0000-4000-8000-000000000002')) = 5, 'B2: the chat list has 5 people: the 4 fictional + himself');
select pg_temp.chk((select id from public.room_present_users('f1000000-0000-4000-8000-000000000002') limit 1) = 'f0000000-0000-4000-8000-000000000002', 'B2: ... and he is first');
select pg_temp.chk((select count(*) from public.room_present_users('f1000000-0000-4000-8000-000000000002') where id::text like 'd4000000-%') = 4, 'B2: the four fictional people are all in the list');
select pg_temp.chk((select people from public.venue_people_counts(array['f1000000-0000-4000-8000-000000000001']::uuid[])) = 5, 'B3: AFTER entering, map and card count = 5 (4 + himself)');
select pg_temp.chk((select count(*) from public.messages where room_id = 'f1000000-0000-4000-8000-000000000002' and id::text like 'd4000000-%' and created_at > now() - interval '24 hours') = 3, 'B4: the 3 seeded messages are readable in the room');
select pg_temp.chk((select count(*) from public.menu_items where business_id = 'f1000000-0000-4000-8000-000000000001' and is_published and is_available) = 6, 'B7: menu: 6 products');
select pg_temp.chk((select count(*) from public.offers where business_id = 'f1000000-0000-4000-8000-000000000001' and is_active and (expires_at is null or expires_at > now())) = 2, 'B7: offers: 2 current offers');
select pg_temp.chk((select count(*) from public.messages where room_id = 'f1000000-0000-4000-8000-000000000002') >= 3, 'B4: reading chat history is allowed');
reset role;
-- the chat purges at 24 h: the seeded messages stay readable for 24 h from the last run, then purge_expired_messages deletes them (a repeat of the seed brings them back)
update public.messages set created_at = now() - interval '25 hours' where id::text like 'd4000000-%';
select public.purge_expired_messages();
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%') = 0, 'B4: after 24 h purge_expired_messages deletes the 3 seeded messages');
SQL
cat "$ROOT/supabase/scripts/review_seed.sql"   # the seed again: renews what the 24 h purge took
cat <<'SQL'
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%' and created_at > now() - interval '24 hours') = 3, 'B4: repeating the seed brings the 3 messages back, fresh');

select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
-- Match: explicit entry (Games -> Match) with and without coordinates
select pg_temp.chk((select public.match_join_venue('f1000000-0000-4000-8000-000000000001') ->> 'status') = 'active', 'B5: match_join_venue (no coordinates) → active');
select pg_temp.chk(jsonb_array_length(public.match_get_deck('f1000000-0000-4000-8000-000000000001', 20)) = 4, 'B5: the deck opens directly with the 4 people');
select pg_temp.chk((select count(*) from jsonb_array_elements(public.match_get_deck('f1000000-0000-4000-8000-000000000001', 20)) c where (c -> 'photos' ->> 0) ~ '^demo/review-seed/demo-[1-4]\.png$') = 4, 'B5: each card points at demo/review-seed/demo-1..4.png');
select pg_temp.chk((select count(distinct c -> 'photos' ->> 0) from jsonb_array_elements(public.match_get_deck('f1000000-0000-4000-8000-000000000001', 20)) c) = 4, 'B5: four different paths (demo-1, demo-2, demo-3, demo-4)');
select pg_temp.chk((select count(*) from public.match_photos where user_id = 'f0000000-0000-4000-8000-000000000002' and path = 'demo/review-seed/demo-reviewer.png' and status = 'approved') = 1, 'B5: his own photo path is demo/review-seed/demo-reviewer.png');
select pg_temp.chk((select count(*) from public.match_profiles where user_id = 'f0000000-0000-4000-8000-000000000002' and gender is not null and seeking is not null) = 1 and (select count(*) from public.user_interests where user_id = 'f0000000-0000-4000-8000-000000000002') = 2, 'B5: the app reads his own profile and interests with his own session (RLS lets it)');
select pg_temp.chk((select count(*) from public.security_logs where action like 'review_%') = 0, 'A: the seed (direct inserts as postgres) writes no security_logs rows: group changes made by the seed are not in the log');
-- Storage: what the app's signed URLs need (policy match_photos_storage_visible: approved row + match_common_business). The 5 files as Juan uploads them (no owner).
reset role;
insert into storage.objects (bucket_id, name) select 'match-photos', 'demo/review-seed/demo-' || n || '.png' from unnest(array['1','2','3','4','reviewer']) n on conflict do nothing;
select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select pg_temp.chk((select count(*) from storage.objects where bucket_id = 'match-photos' and name ~ '^demo/review-seed/demo-[1-4]\.png$') = 4, 'B5: @jchatreview2 can read (signed URL) the 4 photos of the people in his deck');
select pg_temp.chk((select count(*) from storage.objects where bucket_id = 'match-photos' and name = 'demo/review-seed/demo-reviewer.png') = 0, 'B5 (finding): his OWN photo (path outside his uid folder) is not readable by himself: the app shows a placeholder in his own Match profile; the deck gate only counts rows, so it opens');
-- Truth or Dare: accept the terms screen, then pick a category → a round card in the room
select pg_temp.chk((select (public.tod_accept_terms('2026-10')) is not null), 'B6: tod_accept_terms (first time the rules screen appears)');
select pg_temp.chk((select public.tod_create_round('f1000000-0000-4000-8000-000000000002', 'classic', false) ->> 'status') = 'ok', 'B6: picking a category publishes the round card');
select pg_temp.chk((select public.tod_create_round('f1000000-0000-4000-8000-000000000002', 'party', false) ->> 'status') = 'cooldown', 'B6: a second one right away answers cooldown (the screen shows the timer)');
-- B11: report and block the people
select pg_temp.chk(public.report_content('message', 'd4000000-0000-4000-8000-000000000401', 'harassment', null) is not null, 'B11: report a message of a fictional person');
select pg_temp.chk(public.match_report('f1000000-0000-4000-8000-000000000001', 'd4000000-0000-4000-8000-000000000301', 'harassment', null) is not null, 'B11: match_report on a person of the deck (both active in Match at this venue)');
select pg_temp.chk(public.match_report('f1000000-0000-4000-8000-000000000001', 'd4000000-0000-4000-8000-000000000301', 'harassment', null) = public.match_report('f1000000-0000-4000-8000-000000000001', 'd4000000-0000-4000-8000-000000000301', 'harassment', null), 'B11: repeating the same report answers the same id (no duplicate)');
select pg_temp.chk(public.report_content('user', 'd4000000-0000-4000-8000-000000000302', 'spam', null) is not null, 'B11: report a profile (a user)');
select public.block_user('d4000000-0000-4000-8000-000000000303');
select pg_temp.chk((select count(*) from public.room_present_users('f1000000-0000-4000-8000-000000000002')) = 4, 'B11: blocking a person removes them from the chat list (5 → 4)');
select pg_temp.chk(jsonb_array_length(public.match_get_deck('f1000000-0000-4000-8000-000000000001', 20)) = 3, 'B11: ... and from the Match deck (4 → 3)');
reset role;
select pg_temp.chk((select count(*) from public.reports where reporter_id = 'f0000000-0000-4000-8000-000000000002') = 3, 'B11: three reports in the queue');

-- B8: the seed leaves the payments switch and the venue payment settings alone
select pg_temp.chk(not public.platform_payments_enabled(), 'B8: payments_enabled stays false (the seed does not touch platform_flags)');

-- B9: the optional block (uncommented here) works, and going back to stripe works
update public.businesses set pos_payment_mode = 'external' where slug = 'jchat-demo-lounge-y7of';
select pg_temp.chk((select pos_payment_mode from public.businesses where slug = 'jchat-demo-lounge-y7of') = 'external', 'B9: the optional switch to external applies');
update public.businesses set pos_payment_mode = 'stripe' where slug = 'jchat-demo-lounge-y7of';
select pg_temp.chk((select pos_payment_mode from public.businesses where slug = 'jchat-demo-lounge-y7of') = 'stripe', 'B9: and back to stripe');

-- B10: the Work Mode PIN is a bcrypt hash per (person, venue); check it without reading it
insert into public.pos_pins (user_id, business_id, pin_hash) values ('f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', extensions.crypt('123456', extensions.gen_salt('bf')));
select pg_temp.chk((select count(*) from public.pos_pins where user_id = 'f0000000-0000-4000-8000-000000000001' and business_id = 'f1000000-0000-4000-8000-000000000001' and failed_attempts = 0 and locked_until is null) = 1, 'B10: pos_pins row exists for owner + venue, not locked');
select set_config('request.jwt.claims', '{"sub":"f0000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select pg_temp.chk(public.pos_verify_pin('f1000000-0000-4000-8000-000000000001', '123456'), 'B10: the owner opens Work Mode with the PIN (pos_verify_pin = true; no staff row needed)');
select pg_temp.chk(not public.pos_verify_pin('f1000000-0000-4000-8000-000000000001', '000000'), 'B10: a wrong PIN answers false');
reset role;
select pg_temp.chk((select failed_attempts from public.pos_pins where user_id = 'f0000000-0000-4000-8000-000000000001') = 1, 'B10: a wrong PIN counts toward the lock (5 failures lock 15 min)');

-- B12: the reviewer deletes account 2 (what the delete-account function ends with: the row of auth.users goes and the cascade follows)
delete from auth.users where id = 'f0000000-0000-4000-8000-000000000002';
select pg_temp.chk((select count(*) from public.users where lower(username) = 'jchatreview2') = 0, 'B12: the account is gone');
select pg_temp.chk((select count(*) from public.review_group_members where user_id = 'f0000000-0000-4000-8000-000000000002') = 0, 'B12: it leaves the review group (cascade)');
select pg_temp.chk((select count(*) from public.match_photos where id = 'd4000000-0000-4000-8000-000000000699') = 0, 'B12: its seeded photo row goes with it');
select pg_temp.chk((select count(*) from public.users where id::text like 'd4000000-%' and is_test) = 4, 'B12: the four fictional people stay');
select pg_temp.chk((select count(*) from public.review_group_businesses where status = 'active') = 1, 'B12: the venue stays in the group');
-- ... register again as @jchatreview2 (new account, same username, onboarding done) and run the seed once more
insert into auth.users (id, instance_id, aud, role, email) values ('f0000000-0000-4000-8000-000000000007', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rs2b@example.invalid');
insert into public.users (id, username, age_confirmed_at, birth_year) values ('f0000000-0000-4000-8000-000000000007', 'jchatreview2', now(), 1990) on conflict (id) do update set username = excluded.username;
SQL
cat "$ROOT/supabase/scripts/review_seed.sql"   # the seed again: renews what the 24 h purge took
cat <<'SQL'
select pg_temp.chk((select count(*) from public.review_group_members where user_id = 'f0000000-0000-4000-8000-000000000007' and kind = 'reviewer' and status = 'active') = 1, 'B12: the seed puts the new @jchatreview2 back in the group');
select pg_temp.chk((select count(*) from public.match_photos where user_id = 'f0000000-0000-4000-8000-000000000007' and status = 'approved') = 1 and (select count(*) from public.user_interests where user_id = 'f0000000-0000-4000-8000-000000000007') = 2, 'B12: ... and gives it a complete Match profile again');
select pg_temp.chk((select count(*) from public.messages where id::text like 'd4000000-%' and created_at > now() - interval '24 hours') = 3, 'B12: ... and renews messages, offers and presences');

-- the unseed removes only what was seeded
insert into public.messages (room_id, user_id, body) values ('f1000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000003', 'real message');
SQL
cat "$ROOT/supabase/scripts/review_unseed.sql"
cat <<'SQL'
select pg_temp.chk((select count(*) from public.users where id::text like 'd4000000-%') = 0, 'unseed: fictional people gone');
select pg_temp.chk((select count(*) from auth.users where id::text like 'd4000000-%') = 0, 'unseed: fictional auth users gone');
select pg_temp.chk((select count(*) from public.offers where id::text like 'd4000000-%') = 0 and (select count(*) from public.messages where id::text like 'd4000000-%') = 0, 'unseed: offers and messages gone');
select pg_temp.chk((select count(*) from public.menu_items where business_id = 'f1000000-0000-4000-8000-000000000001') = 4, 'unseed: back to the 4 original menu items');
select pg_temp.chk((select count(*) from public.messages where body = 'real message') = 1, 'unseed: a real message stays');
select pg_temp.chk((select count(*) from public.users where username in ('jchatreview','jchatreview2','test','test1','test002')) = 5, 'unseed: the 5 real accounts stay');
select pg_temp.chk((select count(*) from public.review_group_members where note = 'review-seed') = 5, 'unseed: real accounts stay in the group');
select pg_temp.chk((select count(*) from public.businesses where slug = 'jchat-demo-lounge-y7of') = 1, 'unseed: the venue stays');
select 'RESULT|' || ok || '|' || name from t_out;
rollback;
SQL
} | docker exec -i "$C" psql -U postgres -d postgres -At -v ON_ERROR_STOP=1 2>&1 | grep -E "^RESULT|ERROR|DETAIL|CONTEXT" | sed -e 's/RESULT|true|/  ✓ /' -e 's/RESULT|false|/  ✗ /'
