-- JChat 3.0 load test — LARGE seed for the flow scenarios (venue, dms, feed, orders) and the query-plan checks. LOCAL DATABASE ONLY
-- (loadtest/seed.sh --scale pipes this into the local Docker container and nothing else). Run seed.sql first (seed.sh --scale does).
--
-- Volumes (≈ a city with 10,000 active people a day, kept on purpose so that the indexes and the RLS policies are measured on tables
-- of a realistic size and not on 200 rows):
--   10,000 users · 50 venues (each with a room, a 100 m geofence, 20 menu items) · 1.5 M follows (150 per person)
--   100 k posts · 50 k DM conversations · 1 M DM messages · 500 k room messages (last 23 h) · 200 k orders + 400 k order items
-- User ids: a0000000-0000-4000-8000-<n, 12 digits>; venue v: business b…<v>, room c…<v>, lat 40 + v/100, lng -74.
-- Idempotent: a second run adds nothing (it checks a marker row first) and only refreshes the presences.
begin;
set local session_replication_role = replica;   -- the bulk rows skip the triggers (plan limits, notifications, counters)

create temporary table _n on commit drop as select n from generate_series(0, 10000) n;

insert into auth.users (id, instance_id, aud, role, email)
select ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'load' || n || '@example.invalid'
from _n on conflict do nothing;
insert into public.users (id, username) select ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'load' || n from _n on conflict do nothing;

-- 50 venues (venue 1 is seed.sql's "Load Test Bar"; it gets a geofence here)
insert into public.businesses (id, owner_id, name, slug, lat, lng)
select ('b0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, ('a0000000-0000-4000-8000-' || lpad((10000 - v)::text, 12, '0'))::uuid,
       'Load Venue ' || v, 'load-venue-' || v, 40 + v / 100.0, -74.0
from generate_series(2, 50) v on conflict do nothing;
update public.businesses set lat = 40 + 1 / 100.0, lng = -74.0, geofence_radius_m = 100, is_active = true, status = coalesce(status, 'active')
 where id::text like 'b0000000-0000-4000-8000-%';
insert into public.rooms (id, business_id, name)
select ('c0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, ('b0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, 'Main'
from generate_series(2, 50) v on conflict do nothing;
update public.businesses b set lat = 40 + (right(b.id::text, 12))::int / 100.0 where b.id::text like 'b0000000-0000-4000-8000-%';
insert into public.menu_categories (id, business_id, name)
select ('d0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, ('b0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, 'Food'
from generate_series(2, 50) v on conflict do nothing;
insert into public.menu_items (id, category_id, business_id, name, price_cents)
select ('e0000000-0000-4000-' || lpad(v::text, 4, '0') || '-' || lpad(i::text, 12, '0'))::uuid, ('d0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid,
       ('b0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, 'Item ' || i, 300 + i * 25
from generate_series(2, 50) v, generate_series(1, 20) i on conflict do nothing;

-- presence: users 1..1000 in venue 1 (seed.sql), 1001..10000 spread over venues 2..50
insert into public.room_geo_presence (room_id, user_id, expires_at, last_seen_at)
select ('c0000000-0000-4000-8000-' || lpad((2 + (n % 49))::text, 12, '0'))::uuid, ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, now() + interval '1 day', now()
from generate_series(1001, 10000) n
on conflict (room_id, user_id) do update set expires_at = excluded.expires_at;

do $$
begin
  if exists (select 1 from public.posts where caption = 'scale-seed-marker') then
    raise notice 'bulk rows already there';
    return;
  end if;

  -- 150 follows per person (n follows n+1 … n+150, wrapping) → 1.5 M rows
  insert into public.follows (follower_id, following_id, created_at)
  select ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, ('a0000000-0000-4000-8000-' || lpad((1 + ((n + k - 1) % 10000))::text, 12, '0'))::uuid,
         now() - (k * interval '1 hour')
  from generate_series(1, 10000) n, generate_series(1, 150) k
  on conflict do nothing;

  -- 10 posts per person over the last 30 days → 100 k
  insert into public.posts (user_id, caption, created_at)
  select ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'post ' || n || '/' || k, now() - ((n * 7 + k * 4111) % 43200) * interval '1 minute'
  from generate_series(1, 10000) n, generate_series(1, 10) k;
  insert into public.posts (user_id, caption) values ('a0000000-0000-4000-8000-000000000000', 'scale-seed-marker');

  -- 5 conversations started per person (with n+1 … n+5) → 50 k conversations, 20 messages each → 1 M
  insert into public.dm_conversations (user_a, user_b, last_message_at, created_at)
  select least(a, b), greatest(a, b), now() - (k * interval '13 minutes'), now() - interval '20 days'
  from (select ('a0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid a,
               ('a0000000-0000-4000-8000-' || lpad((1 + ((n + k - 1) % 10000))::text, 12, '0'))::uuid b, k
          from generate_series(1, 10000) n, generate_series(1, 5) k) x
  on conflict (user_a, user_b) do nothing;
  insert into public.dm_messages (conversation_id, sender_id, body, created_at, read_at)
  select c.id, case when m % 2 = 0 then c.user_a else c.user_b end, 'dm ' || m, c.last_message_at - (m * interval '3 minutes'),
         case when m > 2 then c.last_message_at end
  from public.dm_conversations c, generate_series(1, 20) m;

  -- 10 k room messages per venue over the last 23 h → 500 k
  insert into public.messages (room_id, user_id, body, created_at)
  select ('c0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, ('a0000000-0000-4000-8000-' || lpad((1 + ((v * 997 + i) % 10000))::text, 12, '0'))::uuid,
         'scale ' || v || '/' || i, now() - (i * interval '8 seconds')
  from generate_series(1, 50) v, generate_series(1, 10000) i;

  -- 200 k past orders (4 k per venue over 60 days, 2 items each), all closed
  insert into public.orders (business_id, user_id, status, order_type, subtotal_cents, total_cents, source, order_number, created_at, paid_at, status_updated_at)
  select ('b0000000-0000-4000-8000-' || lpad(v::text, 12, '0'))::uuid, ('a0000000-0000-4000-8000-' || lpad((1 + ((v * 31 + i) % 10000))::text, 12, '0'))::uuid,
         'delivered', 'counter', 1000, 1000, 'customer_stripe', 90000000 + v * 10000 + i,
         now() - (i * interval '21 minutes'), now() - (i * interval '21 minutes'), now() - (i * interval '21 minutes')
  from generate_series(1, 50) v, generate_series(1, 4000) i;
  insert into public.order_items (order_id, menu_item_id, qty, price_cents, item_status)
  select o.id, 'e0000000-0000-4000-8000-000000000001', 1, 500, 'done'
  from public.orders o, generate_series(1, 2) k where o.order_number >= 90000000;
end $$;

commit;
analyze;
select 'scale seed: users=' || (select count(*) from public.users) || ' venues=' || (select count(*) from public.businesses)
  || ' follows=' || (select count(*) from public.follows) || ' posts=' || (select count(*) from public.posts)
  || ' dm_conv=' || (select count(*) from public.dm_conversations) || ' dm_msgs=' || (select count(*) from public.dm_messages)
  || ' messages=' || (select count(*) from public.messages) || ' orders=' || (select count(*) from public.orders)
  || ' presences=' || (select count(*) from public.room_geo_presence where expires_at > now());
