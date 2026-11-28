#!/usr/bin/env bash
# Prueba LOCAL de la migración 279 (Lote H: seguridad del servidor + interruptor de pagos). TODO dentro de UNA transacción que termina en ROLLBACK
# (258…278 se aplican dentro; la 279 dos veces: idempotente; después su rollback y otra vez la 279; el borrador A7 se prueba al final). Solo contra el contenedor local.
#   bash supabase/scripts/test_279_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

M279="$ROOT/supabase/migrations/279_security_h_payments_switch.sql"
R279="$ROOT/supabase/rollbacks/279_security_h_payments_switch_rollback.sql"
A7="$ROOT/supabase/migrations_draft/A7_realtime_room_policies.sql"
# The A3 guard (a public-bucket check) is the first DO block of the migration: the test runs it again with a non-public bucket.
A3_BLOCK="$(awk '/A3 · DB-1/{a=1} a && /^do \$\$/{f=1} f{print} /^end \$\$;/{if(f){exit}}' "$M279")"
[ -n "$A3_BLOCK" ] || { echo "the A3 block is not in the migration"; exit 2; }

TMP=$(mktemp)
{
cat <<'SQL'
\set ON_ERROR_STOP on
begin;
SQL
for m in $(cd "$ROOT/supabase/migrations" && ls 2[5-7][0-9]_*.sql | sed 's/\.sql$//' | awk -F_ '$1>=258 && $1<=278'); do
  cat "$ROOT/supabase/migrations/$m.sql"
done
cat "$M279"
cat "$M279"
cat <<'SQL'
create temp table t_out (ok boolean, name text) on commit drop;
grant all on t_out to public;
create function pg_temp.chk(c boolean, n text) returns void language sql as $$ insert into t_out values (coalesce(c, false), n) $$;
grant execute on function pg_temp.chk(boolean, text) to public;
create function pg_temp.err(q text, expected text, n text) returns void language plpgsql as $$
begin
  execute q;
  insert into t_out values (false, n || ' (no error)');
exception when others then
  insert into t_out values (sqlerrm like '%' || expected || '%' or sqlstate = expected, n || ' [' || sqlerrm || ']');
end $$;
grant execute on function pg_temp.err(text, text, text) to public;
create function pg_temp.noerr(q text, n text) returns void language plpgsql as $$
begin
  execute q;
  insert into t_out values (true, n);
exception when others then
  insert into t_out values (false, n || ' [' || sqlerrm || ']');
end $$;
grant execute on function pg_temp.noerr(text, text) to public;
create function pg_temp.u(n int) returns uuid language sql as $$ select ('e2790000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
grant execute on function pg_temp.u(int) to public;
create function pg_temp.login(n int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(n), 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
grant execute on function pg_temp.login(int) to public;
create function pg_temp.anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
  perform set_config('role', 'anon', true);
end $$;
grant execute on function pg_temp.anon() to public;

-- people: 1 = owner of venue 500, 2 = customer inside the geofence, 3 = accepted employee, 4 = super admin, 5 = outsider (no geofence), 6 = second customer
insert into auth.users (id, instance_id, aud, role, email)
  select pg_temp.u(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'u279' || n || '@example.com' from generate_series(1, 6) n;
insert into public.users (id, username) select pg_temp.u(n), 'u279_' || n from generate_series(1, 6) n on conflict (id) do nothing;
update public.users set role = 'super_admin' where id = pg_temp.u(4);
update public.users set plan = 'pro' where id = pg_temp.u(2);
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, status, is_active) values
  (pg_temp.u(500), pg_temp.u(1), 'Bar 279', 'bar-279-xx', 'verified', true),
  (pg_temp.u(501), pg_temp.u(1), 'Bar 279 closed', 'bar-279-yy', 'closed', false);
insert into public.rooms (id, business_id, name, is_main, chat_theme_id) values
  (pg_temp.u(600), pg_temp.u(500), 'Main', true, 1), (pg_temp.u(601), pg_temp.u(500), 'Other', false, 1);
insert into public.employees (business_id, user_id, status) values (pg_temp.u(500), pg_temp.u(3), 'accepted');
insert into public.room_geo_presence (room_id, user_id, expires_at, last_seen_at) values
  (pg_temp.u(600), pg_temp.u(2), now() + interval '5 minutes', now()), (pg_temp.u(600), pg_temp.u(6), now() - interval '1 minute', now() - interval '11 minutes');
set local session_replication_role = origin;

-- ───────── 0. structure after applying 279 twice ─────────
select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = 'public.businesses'::regclass and tgname = 'trg_businesses_client_insert_guard' and not tgisinternal), '0: one A1 trigger on businesses (279 applied twice)');
select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = 'public.reports'::regclass and tgname = 'trg_reports_client_sanitize' and not tgisinternal), '0: one A4 trigger on reports');
select pg_temp.chk((select count(*) = 1 from pg_trigger where tgrelid = 'public.dm_messages'::regclass and tgname = 'trg_dm_media_source_guard' and not tgisinternal)
  and (select count(*) = 1 from pg_trigger where tgrelid = 'public.messages'::regclass and tgname = 'trg_messages_media_source_guard' and not tgisinternal), '0: one A6 trigger on dm_messages and one on messages');
select pg_temp.chk((select count(*) = 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'storage: public read public buckets'), '0: one storage policy "public read public buckets" (not duplicated)');
select pg_temp.chk((select count(*) = 1 from public.platform_flags), '0: platform_flags has exactly one row after 279 twice');
select pg_temp.chk((select tgname from pg_trigger where tgrelid = 'public.reports'::regclass and not tgisinternal and tgtype & 2 = 2 and tgtype & 4 = 4 order by tgname limit 1) = 'trg_reports_client_sanitize', '0: A4 trigger is the FIRST BEFORE INSERT trigger on reports (alphabetical order)');

-- ───────── A1. businesses insert ─────────
select pg_temp.login(2);
insert into public.businesses (id, owner_id, name, slug, status, plan, is_verified, verified_at, verified_by, stripe_account_id, stripe_charges_enabled, stripe_payouts_enabled, stripe_details_submitted, affiliate_attributed_at, affiliate_attribution_source)
  values (pg_temp.u(510), pg_temp.u(2), 'Forged', 'bar-279-forged', 'pending_verification', 'free', true, now(), pg_temp.u(2), 'acct_1Forged', true, true, true, now(), 'manual');
reset role;
select pg_temp.chk((select not is_verified and verified_at is null and verified_by is null and stripe_account_id is null and not stripe_charges_enabled and not stripe_payouts_enabled and not stripe_details_submitted
                           and affiliate_attributed_at is null and affiliate_attribution_source is null from public.businesses where id = pg_temp.u(510)), 'A1: an owner insert with forged verification / Stripe / affiliate columns is stored clean');
select pg_temp.chk((select name = 'Forged' and status = 'pending_verification' and plan = 'free' and owner_id = pg_temp.u(2) from public.businesses where id = pg_temp.u(510)), 'A1: the legitimate columns of that insert are kept');
insert into public.businesses (id, owner_id, name, slug, status, plan, is_verified, stripe_account_id, stripe_charges_enabled) values (pg_temp.u(511), pg_temp.u(2), 'Service', 'bar-279-service', 'verified', 'free', true, 'acct_1Real', true);
select pg_temp.chk((select is_verified and stripe_account_id = 'acct_1Real' and stripe_charges_enabled from public.businesses where id = pg_temp.u(511)), 'A1: a server-side insert (service role / definer function) keeps verification and Stripe (the guard only acts for authenticated/anon)');
select pg_temp.login(4);
insert into public.businesses (id, owner_id, name, slug, status, plan, is_verified, stripe_account_id) values (pg_temp.u(512), pg_temp.u(4), 'Admin made', 'bar-279-admin', 'pending_verification', 'free', true, 'acct_1Admin');
reset role;
select pg_temp.chk((select is_verified and stripe_account_id = 'acct_1Admin' from public.businesses where id = pg_temp.u(512)), 'A1: a platform admin inserting a business keeps what they set');
select pg_temp.login(2);
select pg_temp.err('update public.businesses set is_verified = true where id = ''' || pg_temp.u(510) || '''', 'permission denied', 'A1: the owner still cannot update is_verified (unchanged)');
reset role;

-- ───────── A2. anon column grants on businesses ─────────
select pg_temp.chk(not has_table_privilege('anon', 'public.businesses', 'select'), 'A2: anon has no table-level SELECT on businesses');
select pg_temp.chk(bool_and(has_column_privilege('anon', 'public.businesses', c, 'select')), 'A2: anon can read every column the public web and the app read')
  from unnest(array['id','slug','name','category','description','cover_url','icon_emoji','icon_url','logo_url','hours','address','subdomain','menu_mode','external_menu_url','menu_card_effect','menu_template_id','menu_palette_id','pos_payment_mode','status','is_active','updated_at']) c;
select pg_temp.chk(bool_and(not has_column_privilege('anon', 'public.businesses', c, 'select')), 'A2: anon cannot read owner_id, stripe_*, tax_rate, payout_frequency, affiliate_*, sales_location_id, verified_*, kds_settings, brand_kit, plan, lat/lng')
  from unnest(array['owner_id','stripe_account_id','stripe_charges_enabled','stripe_payouts_enabled','stripe_details_submitted','tax_rate','payout_frequency','referred_by_affiliate_id','affiliate_attributed_at','affiliate_attribution_source','sales_location_id','verified_by','verified_at','is_verified','kds_settings','brand_kit','plan','lat','lng','geofence_polygon']) c;
select pg_temp.chk(bool_and(has_column_privilege('authenticated', 'public.businesses', c, 'select')), 'A2: authenticated keeps reading owner_id, stripe_account_id, tax_rate, kds_settings (unchanged)')
  from unnest(array['owner_id','stripe_account_id','tax_rate','kds_settings','plan','lat']) c;
select pg_temp.anon();
select pg_temp.noerr('select id, slug, name, category, description, cover_url, icon_emoji, hours, address, subdomain, logo_url, menu_mode, external_menu_url, menu_card_effect, menu_template_id, menu_palette_id, pos_payment_mode, status, is_active, updated_at from public.businesses where status = ''verified'' and is_active order by updated_at desc limit 5', 'A2: anon: the explicit-column read of the public web works');
select pg_temp.noerr('select menu_mode, external_menu_url from public.businesses where slug = ''bar-279-xx''', 'A2: anon: the app read (WebNoVenueScreen) works');
select pg_temp.chk((select count(*) = 1 from public.businesses where slug = 'bar-279-xx'), 'A2: anon sees the visible venue and not the closed one');
select pg_temp.err('select * from public.businesses', 'permission denied', 'A2: anon: select * is refused');
select pg_temp.err('select owner_id from public.businesses', 'permission denied', 'A2: anon: select owner_id is refused');
select pg_temp.err('select stripe_account_id from public.businesses', 'permission denied', 'A2: anon: select stripe_account_id is refused');
select pg_temp.err('select id from public.businesses where owner_id is not null', 'permission denied', 'A2: anon: filtering by owner_id is refused too');
select pg_temp.noerr('select count(*) from public.menu_items', 'A2: anon: reading menu_items still works although its owner policy mentions businesses.owner_id');
select pg_temp.noerr('select count(*) from public.menu_categories', 'A2: anon: reading menu_categories still works');
select pg_temp.noerr('select count(*) from public.offers', 'A2: anon: reading offers still works');
select pg_temp.noerr('select count(*) from public.reviews', 'A2: anon: reading reviews still works');
select pg_temp.noerr('select count(*) from public.rooms', 'A2: anon: reading rooms still works');
select pg_temp.noerr('select count(*) from public.posts', 'A2: anon: reading posts still works');
reset role;

-- ───────── A3. storage listing ─────────
insert into storage.buckets (id, name, public) values ('avatars', 'avatars', true), ('covers', 'covers', true), ('post-media', 'post-media', true), ('menu-photos', 'menu-photos', true) on conflict (id) do nothing;
insert into storage.objects (bucket_id, name, owner) values
  ('avatars', pg_temp.u(2) || '/a.jpg', pg_temp.u(2)), ('avatars', pg_temp.u(5) || '/a.jpg', pg_temp.u(5)),
  ('post-media', pg_temp.u(2) || '/p.jpg', pg_temp.u(2)),
  ('menu-photos', pg_temp.u(500) || '/m.webp', pg_temp.u(1)), ('menu-photos', pg_temp.u(500) || '/m2.webp', null);
select pg_temp.chk((select roles::text = '{authenticated}' from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'storage: public read public buckets'), 'A3: the broad SELECT policy is now for authenticated only');
select pg_temp.anon();
select pg_temp.chk((select count(*) = 0 from storage.objects where bucket_id in ('avatars','covers','post-media','menu-photos')), 'A3: anon lists nothing in the four public buckets');
reset role;
select pg_temp.login(2);
select pg_temp.chk((select count(*) = 2 and bool_and(owner = pg_temp.u(2)) from storage.objects where bucket_id in ('avatars','covers','post-media','menu-photos')), 'A3: a user sees only their own objects (not another user''s avatar, not other people''s files)');
reset role;
select pg_temp.login(1);
select pg_temp.chk((select count(*) = 2 from storage.objects where bucket_id = 'menu-photos'), 'A3: the venue owner sees the objects of their business folder in menu-photos (own upload + others in the folder)');
select pg_temp.chk((select count(*) = 0 from storage.objects where bucket_id = 'avatars'), 'A3: the venue owner does not see other people''s avatars');
reset role;
update storage.buckets set public = false where id = 'covers';
SQL
echo "select pg_temp.err(\$t\$ $A3_BLOCK \$t\$, '279 A3', 'A3: a non-public bucket stops the migration with a clear error');"
cat <<'SQL'
update storage.buckets set public = true where id = 'covers';

-- ───────── A4. reports ─────────
select pg_temp.login(2);
select public.report_content('user', pg_temp.u(1), 'spam', null);
reset role;
select pg_temp.chk((select status = 'pending' and snapshot is not null and snapshot ? 'username' and priority = 'normal' from public.reports where reporter_id = pg_temp.u(2) and reported_user_id = pg_temp.u(1)), 'A4: the report_content RPC still builds the snapshot and status (the guard ignores the definer function)');
select pg_temp.login(2);
insert into public.reports (id, reporter_id, reported_user_id, content_type, reason, status, priority, resolution, resolved_at, resolved_by, admin_note, snapshot, evidence, evidence_copied_at)
  values (pg_temp.u(700), pg_temp.u(2), pg_temp.u(5), 'user', 'harassment', 'resolved', 'urgent', 'banned', now(), pg_temp.u(2), 'forged note', '{"a":1}'::jsonb, '[{"bucket":"x"}]'::jsonb, now());
insert into public.reports (id, reporter_id, reported_user_id, content_type, reason, priority) values (pg_temp.u(701), pg_temp.u(2), pg_temp.u(5), 'user', 'child_safety', 'normal');
insert into public.reports (id, reporter_id, reported_user_id, content_type, reason, priority) values (pg_temp.u(702), pg_temp.u(2), pg_temp.u(5), 'user', 'threat_violence', 'urgent');
reset role;
select pg_temp.chk((select status = 'pending' and priority = 'normal' and resolution is null and resolved_at is null and resolved_by is null and admin_note is null and snapshot is null and evidence = '[]'::jsonb and evidence_copied_at is null
                           from public.reports where id = pg_temp.u(700)), 'A4: a direct insert with forged status/priority/resolution/note/snapshot/evidence is stored as a fresh pending report');
select pg_temp.chk((select priority = 'urgent' from public.reports where id = pg_temp.u(701)), 'A4: reason child_safety still becomes urgent (trg_reports_priority runs after the guard)');
select pg_temp.chk((select priority = 'high' from public.reports where id = pg_temp.u(702)), 'A4: reason threat_violence with a forged urgent priority becomes high (computed, not copied)');
select pg_temp.login(4);
insert into public.reports (id, reporter_id, reported_user_id, content_type, reason, status, admin_note) values (pg_temp.u(703), pg_temp.u(4), pg_temp.u(5), 'user', 'spam', 'resolved', 'admin note');
reset role;
select pg_temp.chk((select status = 'resolved' and admin_note = 'admin note' from public.reports where id = pg_temp.u(703)), 'A4: a platform admin keeps what they set');
insert into public.reports (reporter_id, reported_user_id, content_type, reason) select pg_temp.u(2), pg_temp.u(5), 'user', 'spam' from generate_series(1, 20);
select pg_temp.login(2);
select pg_temp.err('insert into public.reports (reporter_id, reported_user_id, content_type, reason) values (''' || pg_temp.u(2) || ''', ''' || pg_temp.u(5) || ''', ''user'', ''spam'')', 'report_limit', 'A4: the 21st report of the day through a direct insert is refused');
reset role;

-- ───────── A5. menu_items ─────────
set local session_replication_role = replica;
insert into public.menu_categories (id, business_id, name) values (pg_temp.u(800), pg_temp.u(500), 'c'), (pg_temp.u(801), pg_temp.u(501), 'c2');
insert into public.menu_items (id, business_id, category_id, name, price_cents, is_published) values
  (pg_temp.u(810), pg_temp.u(500), pg_temp.u(800), 'published', 100, true),
  (pg_temp.u(811), pg_temp.u(500), pg_temp.u(800), 'draft', 100, false),
  (pg_temp.u(812), pg_temp.u(501), pg_temp.u(801), 'closed venue', 100, true);
set local session_replication_role = origin;
select pg_temp.anon();
select pg_temp.chk((select count(*) = 1 and bool_and(name = 'published') from public.menu_items), 'A5: anon sees only the published item of a visible venue');
reset role;
select pg_temp.login(5);
select pg_temp.chk((select count(*) = 1 and bool_and(name = 'published') from public.menu_items), 'A5: another signed-in user sees only the published item of a visible venue');
reset role;
select pg_temp.login(1);
select pg_temp.chk((select count(*) = 2 from public.menu_items), 'A5: the owner sees the published and the draft item of their venue (a closed venue is hidden from everyone but the admin, as in 265)');
reset role;
select pg_temp.login(3);
select pg_temp.chk((select count(*) = 2 from public.menu_items), 'A5: an accepted employee sees the published and the draft item of their venue');
reset role;
select pg_temp.login(4);
select pg_temp.chk((select count(*) = 3 from public.menu_items), 'A5: a platform admin sees everything');
reset role;
select pg_temp.chk((select qual is not null and qual like '%menu_item_visible%' from pg_policies where tablename = 'menu_items' and policyname = 'menu_items: public read'), 'A5: the public read policy now calls menu_item_visible');

-- ───────── A6. media sources ─────────
insert into public.dm_conversations (id, user_a, user_b, first_sender_id, awaiting_reply) values (pg_temp.u(900), pg_temp.u(1), pg_temp.u(2), pg_temp.u(1), false);
select pg_temp.login(1);
select pg_temp.noerr('insert into public.dm_messages (id, conversation_id, sender_id, body, media_url) values (''' || pg_temp.u(910) || ''', ''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''hi'', ''' || pg_temp.u(900) || '/' || pg_temp.u(1) || '/1790000000000_ab12cd.jpg'')', 'A6: DM: the app''s own path {conversation}/{sender}/{file} is accepted');
select pg_temp.noerr('insert into public.dm_messages (id, conversation_id, sender_id, voice_url, voice_duration_s) values (''' || pg_temp.u(911) || ''', ''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''' || pg_temp.u(900) || '/' || pg_temp.u(1) || '/v.m4a'', 5)', 'A6: DM: a voice note path of the author is accepted');
select pg_temp.noerr('insert into public.dm_messages (id, conversation_id, sender_id, body) values (''' || pg_temp.u(912) || ''', ''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''just text'')', 'A6: DM: a text message without media is accepted');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, media_url) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''https://evil.example.com/x.jpg'')', 'dm_media_source_invalid', 'A6: DM: an external https URL is refused');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, media_url) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/post-media/' || pg_temp.u(1) || '/x.jpg'')', 'dm_media_source_invalid', 'A6: DM: even a URL of the project''s public bucket is refused (DM photos are paths in dm-media)');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, media_url) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''file:///var/mobile/x.jpg'')', 'dm_media_source_invalid', 'A6: DM: file:// is refused');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, media_url) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''' || pg_temp.u(900) || '/' || pg_temp.u(2) || '/x.jpg'')', 'dm_media_source_invalid', 'A6: DM: the folder of the OTHER user is refused');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, media_url) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''' || pg_temp.u(900) || '/' || pg_temp.u(1) || '/../' || pg_temp.u(2) || '/x.jpg'')', 'dm_media_source_invalid', 'A6: DM: a path with ../ is refused');
select pg_temp.err('insert into public.dm_messages (conversation_id, sender_id, voice_url, voice_duration_s) values (''' || pg_temp.u(900) || ''', ''' || pg_temp.u(1) || ''', ''https://evil.example.com/v.m4a'', 5)', 'dm_media_source_invalid', 'A6: DM: an external voice_url is refused');
reset role;
-- the server verdicts (a service-role call: no user in the JWT)
select set_config('request.jwt.claims', '', true);
select pg_temp.chk((select media_moderation = 'pending' from public.dm_messages where id = pg_temp.u(910)), 'A6: DM: the accepted photo is pending moderation as before');
select public.dm_photo_set_verdict(pg_temp.u(910), 'rejected', null);
select pg_temp.chk((select reason = 'other' and priority = 'normal' and details not like '%explicit%' and snapshot ->> 'cause' = 'invalid_media_source' from public.reports where content_id = pg_temp.u(910) and content_type = 'dm_message'),
  'A6: a rejection without scores (invalid source) creates a NORMAL report with reason other, not the "explicit photo detected" one');
insert into public.dm_messages (id, conversation_id, sender_id, media_url) values (pg_temp.u(913), pg_temp.u(900), pg_temp.u(1), pg_temp.u(900) || '/' || pg_temp.u(1) || '/y.jpg');
select public.dm_photo_set_verdict(pg_temp.u(913), 'rejected', '{"adult":"VERY_LIKELY"}'::jsonb);
select pg_temp.chk((select reason = 'sexual_content' and priority = 'urgent' and details like '%explicit photo detected%' from public.reports where content_id = pg_temp.u(913) and content_type = 'dm_message'), 'A6: a SafeSearch rejection (with scores) still creates the urgent sexual_content report');
insert into public.dm_messages (id, conversation_id, sender_id, media_url) values (pg_temp.u(914), pg_temp.u(900), pg_temp.u(1), 'https://evil.example.com/server.jpg');
select pg_temp.chk((select media_moderation = 'pending' from public.dm_messages where id = pg_temp.u(914)), 'A6: a server-side insert (service role) is not blocked by the guard');

select pg_temp.login(2);
select pg_temp.noerr('insert into public.messages (id, room_id, user_id, body, type, media_url) values (''' || pg_temp.u(920) || ''', ''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''photo'', ''https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/post-media/' || pg_temp.u(2) || '/1790000000000.jpg'')', 'A6: room: a photo URL of the project''s post-media in the author''s folder is accepted');
select pg_temp.noerr('insert into public.messages (id, room_id, user_id, body, type, media_url) values (''' || pg_temp.u(921) || ''', ''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''voice'', ''room/' || pg_temp.u(600) || '/' || pg_temp.u(2) || '/v.m4a'')', 'A6: room: a voice path room/{room}/{uid}/{file} is accepted');
select pg_temp.noerr('insert into public.messages (id, room_id, user_id, body, type) values (''' || pg_temp.u(922) || ''', ''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', ''hello'', ''text'')', 'A6: room: a text message is accepted');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''photo'', ''https://evil.example.com/x.jpg'')', 'message_media_source_invalid', 'A6: room: an external photo URL is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''photo'', ''https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/post-media/' || pg_temp.u(5) || '/x.jpg'')', 'message_media_source_invalid', 'A6: room: a project URL in ANOTHER user''s folder is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''photo'', ''https://klfsgcfoahdtkojyqspd.supabase.co.evil.com/storage/v1/object/public/post-media/' || pg_temp.u(2) || '/x.jpg'')', 'message_media_source_invalid', 'A6: room: a look-alike host (…supabase.co.evil.com) is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''photo'', ''https://klfsgcfoahdtkojyqspd.supabase.co/storage/v1/object/public/avatars/' || pg_temp.u(2) || '/x.jpg'')', 'message_media_source_invalid', 'A6: room: a photo from a bucket other than post-media is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''voice'', ''room/' || pg_temp.u(601) || '/' || pg_temp.u(2) || '/v.m4a'')', 'message_media_source_invalid', 'A6: room: a voice path of a DIFFERENT room is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', '''', ''voice'', ''https://evil.example.com/v.m4a'')', 'message_media_source_invalid', 'A6: room: an external voice URL is refused');
select pg_temp.err('insert into public.messages (room_id, user_id, body, type, media_url) values (''' || pg_temp.u(600) || ''', ''' || pg_temp.u(2) || ''', ''x'', ''text'', ''https://evil.example.com/x.jpg'')', 'message_media_source_invalid', 'A6: room: a text message cannot carry a media_url');
reset role;
insert into public.messages (id, room_id, user_id, body, type, media_url) values (pg_temp.u(923), pg_temp.u(600), pg_temp.u(2), '', 'photo', 'https://x.example/legacy.jpg');
select pg_temp.chk((select count(*) = 1 from public.messages where id = pg_temp.u(923)), 'A6: a server-side insert of a room message is not blocked');

-- ───────── A8. payments switch ─────────
select pg_temp.chk((select payments_enabled = false from public.platform_flags), 'A8: payments are OFF by default');
select pg_temp.chk(not public.platform_payments_enabled(), 'A8: platform_payments_enabled() is false');
select pg_temp.anon();
select pg_temp.chk(not public.platform_payments_enabled(), 'A8: anon can call the RPC (false)');
select pg_temp.err('select * from public.platform_flags', 'permission denied', 'A8: anon cannot read the table');
reset role;
select pg_temp.login(2);
select pg_temp.chk(not public.platform_payments_enabled(), 'A8: authenticated can call the RPC (false)');
select pg_temp.err('select * from public.platform_flags', 'permission denied', 'A8: authenticated cannot read the table');
select pg_temp.err('update public.platform_flags set payments_enabled = true', 'permission denied', 'A8: authenticated cannot switch payments on');
select pg_temp.err('insert into public.platform_flags (id, payments_enabled) values (true, true)', 'permission denied', 'A8: authenticated cannot insert');
reset role;
select pg_temp.chk((select relrowsecurity from pg_class where oid = 'public.platform_flags'::regclass) and not exists (select 1 from pg_policies where tablename = 'platform_flags'), 'A8: RLS on, no policies');
select pg_temp.chk(has_table_privilege('service_role', 'public.platform_flags', 'select') and has_table_privilege('service_role', 'public.platform_flags', 'update') and has_function_privilege('service_role', 'public.platform_payments_enabled()', 'execute'), 'A8: service_role reads and writes the flag');
select pg_temp.err('insert into public.platform_flags (id, payments_enabled) values (false, false)', 'violates', 'A8: only one row is possible (id must be true)');
update public.platform_flags set payments_enabled = true;
select pg_temp.chk(public.platform_payments_enabled(), 'A8: after the service switches it on, the RPC returns true');
select pg_temp.login(2);
select pg_temp.chk(public.platform_payments_enabled(), 'A8: ... also for authenticated');
reset role;

-- ───────── R. the rollback puts production back, and 279 can be applied again ─────────
SQL
cat "$R279"
cat <<'SQL'
select pg_temp.chk(has_table_privilege('anon', 'public.businesses', 'select') and has_column_privilege('anon', 'public.businesses', 'owner_id', 'select'), 'R: rollback: anon reads businesses again');
select pg_temp.chk(to_regclass('public.platform_flags') is null and to_regprocedure('public.platform_payments_enabled()') is null and to_regprocedure('public.menu_item_visible(uuid,boolean)') is null, 'R: rollback: the flag table and the new functions are gone');
select pg_temp.chk(not exists (select 1 from pg_trigger where tgname in ('trg_businesses_client_insert_guard','trg_reports_client_sanitize','trg_dm_media_source_guard','trg_messages_media_source_guard') and not tgisinternal), 'R: rollback: the four guards are gone');
select pg_temp.chk((select roles::text = '{public}' from pg_policies where tablename = 'objects' and policyname = 'storage: public read public buckets') and (select qual = '(bucket_id = ANY (ARRAY[''avatars''::text, ''covers''::text, ''post-media''::text, ''menu-photos''::text]))' from pg_policies where tablename = 'objects' and policyname = 'storage: public read public buckets'), 'R: rollback: the storage policy is the production one');
select pg_temp.chk((select qual = 'true' from pg_policies where tablename = 'menu_items' and policyname = 'menu_items: public read'), 'R: rollback: menu_items public read is true again');
select pg_temp.chk(pg_get_functiondef('public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure) !~ 'invalid_media_source', 'R: rollback: dm_photo_set_verdict is the production body');
SQL
cat "$M279"
cat <<'SQL'
select pg_temp.chk(not has_table_privilege('anon', 'public.businesses', 'select') and not has_column_privilege('anon', 'public.businesses', 'owner_id', 'select') and to_regclass('public.platform_flags') is not null and (select payments_enabled = false from public.platform_flags), 'R: 279 applies again after the rollback (payments off again)');
select pg_temp.chk((select count(*) = 1 from pg_policies where tablename = 'objects' and policyname = 'storage: public read public buckets' and roles::text = '{authenticated}'), 'R: ... and the storage policy is the new one again');

-- ───────── A7 (draft, not a migration). realtime.messages policies for presence:<room> / room:<room> ─────────
SQL
cat "$A7"
cat <<'SQL'
select pg_temp.chk((select count(*) = 2 from pg_policies where schemaname = 'realtime' and tablename = 'messages' and policyname like 'rt: room members%'), 'A7: the two realtime.messages policies are created (the migration role may create them)');
select pg_temp.chk((select roles::text = '{authenticated}' from pg_policies where schemaname = 'realtime' and tablename = 'messages' and policyname = 'rt: room members read presence and room broadcast'), 'A7: policies are for authenticated only (anon has none)');
select pg_temp.login(2);
select pg_temp.chk(public.realtime_room_allowed('presence:' || pg_temp.u(600)), 'A7: a customer with a valid geo presence may join presence:<room>');
select pg_temp.chk(public.realtime_room_allowed('room:' || pg_temp.u(600)), 'A7: ... and room:<room>');
select pg_temp.chk(not public.realtime_room_allowed('presence:' || pg_temp.u(601)), 'A7: ... but not another room of the venue (no geo presence there)');
select pg_temp.chk(not public.realtime_room_allowed('presence:' || pg_temp.u(600) || '/x') and not public.realtime_room_allowed('other:' || pg_temp.u(600)) and not public.realtime_room_allowed(null) and not public.realtime_room_allowed('presence:not-a-uuid'), 'A7: malformed or foreign topics are refused');
reset role;
select pg_temp.login(6);
select pg_temp.chk(not public.realtime_room_allowed('presence:' || pg_temp.u(600)), 'A7: a customer whose geo presence EXPIRED is refused');
reset role;
select pg_temp.login(5);
select pg_temp.chk(not public.realtime_room_allowed('presence:' || pg_temp.u(600)), 'A7: an outsider with no geo presence is refused');
reset role;
select pg_temp.login(1);
select pg_temp.chk(public.realtime_room_allowed('presence:' || pg_temp.u(600)) and public.realtime_room_allowed('room:' || pg_temp.u(601)), 'A7: the venue owner may join every room of their venue');
reset role;
select pg_temp.login(3);
select pg_temp.chk(public.realtime_room_allowed('presence:' || pg_temp.u(600)), 'A7: an accepted employee may join');
reset role;
select pg_temp.anon();
select pg_temp.err('select public.realtime_room_allowed(''presence:' || pg_temp.u(600) || ''')', 'permission denied', 'A7: anon cannot even call the helper');
reset role;
-- the policies as Realtime evaluates them: a row of realtime.messages for the topic, read and written with the user's role
select set_config('realtime.topic', 'presence:' || pg_temp.u(600), true);
do $t$
declare ok_in boolean; ok_other boolean; ok_anon boolean;
begin
  -- Realtime checks the policies with an INSERT/SELECT on realtime.messages that it rolls back; here a real row is made as the table owner first.
  begin
    insert into realtime.messages (topic, extension, payload, event, private) values ('presence:' || pg_temp.u(600), 'presence', '{}'::jsonb, 'x', true);
  exception when others then
    insert into t_out values (true, 'A7: (info) could not insert a probe row in realtime.messages here [' || sqlerrm || ']; policy evaluation checked through the helper only');
    return;
  end;
  perform pg_temp.login(2);
  select count(*) > 0 into ok_in from realtime.messages where extension = 'presence';
  perform set_config('realtime.topic', 'presence:' || pg_temp.u(601), true);
  select count(*) > 0 into ok_other from realtime.messages where extension = 'presence';
  perform pg_temp.anon();
  perform set_config('realtime.topic', 'presence:' || pg_temp.u(600), true);
  select count(*) > 0 into ok_anon from realtime.messages where extension = 'presence';
  reset role;
  insert into t_out values (ok_in and not ok_other and not ok_anon, 'A7: realtime.messages SELECT policy: a customer reads their room topic, not another room''s, anon reads nothing');
end $t$;

select 'RESULT|' || (case when ok then 'ok' else 'FAIL' end) || '|' || name from t_out order by 1;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$TMP" 2>&1)
if [ -n "${KEEP:-}" ]; then cp "$TMP" "$KEEP"; fi   # KEEP=/path/to/file keeps the generated SQL for debugging
rm -f "$TMP"
echo "$OUT" | grep -E -B3 -A3 "ERROR|FATAL|psql:" | head -30
echo "$OUT" | grep '^RESULT|' | sed -e 's/^RESULT|ok|/  ✓ /' -e 's/^RESULT|FAIL|/  ✗ /'
N=$(echo "$OUT" | grep -c '^RESULT|ok|'); F=$(echo "$OUT" | grep -c '^RESULT|FAIL|'); E=$(echo "$OUT" | grep -c 'ERROR')
echo "$N ok, $F failed, $E errors"
[ "$F" = 0 ] && [ "$E" = 0 ] && [ "$N" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; exit 1; }
