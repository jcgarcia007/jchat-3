# JChat 3.0 — load tests and SQL tests (LOCAL)

Everything here runs against a **local Supabase in Docker**. Nothing touches the production project, `jchat.cloud`, Stripe or Vercel.
Every script checks the target when it starts and stops with an error if it is not `localhost` / `127.0.0.1`
(`run.sh`, `run-sql-tests.sh`, `seed.sh` check the Docker socket and the local container; `lib/common.js` checks the URL again inside k6).

## Requirements

- Docker Desktop running, Supabase CLI, k6 (`brew install k6`), Python 3 (only for `summarize.py`).
- About 8 GB of RAM for Docker. The 1000-user levels are heavy: close other things first.

## Repeat everything

```bash
bash loadtest/local-up.sh           # starts the local Supabase from supabase/migrations (245 baseline + 246 extras + newer); run again to `db reset`
bash loadtest/run-sql-tests.sh      # 110 SQL checks (supabase/tests/*.sql), each in a transaction that is rolled back
bash loadtest/run-all.sh            # read, realtime, gifts × 10, 100, 1000 VUs (1 min ramp + 3 min hold ≈ 40 min)
python3 loadtest/summarize.py       # the results table
bash loadtest/local-up.sh --down    # stops the local stack
```

One scenario at one level: `bash loadtest/run.sh read 100`. A quick check: `LOADTEST_RAMP=10s LOADTEST_HOLD=20s bash loadtest/run.sh gifts 10`.

Results go to `loadtest/results/` (git-ignored): `<scenario>-<VUs>.html` (k6 web dashboard export), `.json` (summary), `.stats.csv`
(docker stats of db / rest / realtime / kong / auth every 10 s), `saturated.txt`, `INFORME.md`.

## What is tested

| Scenario | File | What a virtual user does |
|---|---|---|
| read | `scenarios/read.js` | room messages, room list, menu, `venue_present_users` (100 ids), `gift_available`; ~1 s think time |
| realtime | `scenarios/realtime.js` | one WebSocket on the room channel (presence + postgres_changes), 1 message / 30 s (broadcast + INSERT in `messages`) for 2 min |
| gifts | `scenarios/gifts.js` | `gift_offer_create` → `gift_offer_cancel`, no Stripe |

Seed (`seed.sql`): 1001 users (auth + public), 1 venue with a room, 10 tables, a 20-item menu, a live `room_geo_presence` for every user and
200 messages. Tokens are minted in k6 with the **local** stack's JWT secret (read from `supabase status`, never printed).

Thresholds: p95 < 500 ms and < 1 % failed requests on the HTTP scenarios; ≥ 99 % joins and join p95 < 2 s on realtime.
`run-all.sh` stops raising the level of a scenario when a level ends with > 20 % failed requests (`results/saturated.txt` says where).

## How the local database is built

`local-up.sh` runs the real `supabase start` (or `supabase db reset` when it is already up) on a scratch folder whose `supabase/migrations`
is a symlink to the repo's: `245_baseline.sql` (production's schema as of 2026-10-27) + `246_baseline_extras.sql` (storage buckets and policies,
the pg_cron jobs, the auth.users trigger) + anything numbered 247 or more. The 241 migrations that led there are in `supabase/migrations_archive/`
(history; the CLI does not read it, which is why the old duplicate versions 033/034 and the 173a/173b/198c suffixes no longer matter). See
`docs/MIGRATIONS_BASELINE_PLAN.md`.

## Flows on a large seed (Dec 2026)

`seed-scale.sql` adds 10,000 users, 50 venues (100 m geofence), 1.5 M follows, 100 k posts, 50 k DM conversations with 1 M messages,
500 k room messages and 200 k orders, so indexes and RLS are measured on realistic tables (about 1 min to load).

```bash
bash loadtest/seed.sh && docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -v ON_ERROR_STOP=1 < loadtest/seed-scale.sql
bash loadtest/run-flows.sh                    # venue, dms, feed, orders, realtime-dms, realtime × 10, 100, 500, 1000 (≈ 1 h)
```

| Flow | File | What a virtual user does |
|---|---|---|
| venue | `scenarios/venue.js` | geofence join → 50 messages → who is here (`room_people_tables`), then a message 1 in 6 turns and the people list again |
| dms | `scenarios/dms.js` | the DM tab exactly as `services/dms.ts` builds it (2 requests per conversation), open one, send one |
| feed | `scenarios/feed.js` | following ids → 2 feed pages (`in.(150 ids)`) → a like → `profile_counts` |
| orders | `scenarios/orders.js` | menu → `create_paid_order` as the webhook calls it (local service_role, no Stripe) → `my_active_orders`; every 10th VU is staff (`owner_open_orders`) |
| realtime-dms | `scenarios/realtime-dms.js` | one socket with the app's unfiltered `dm_messages` listener, a DM every 20 s; `LOADTEST_DM_FILTER=1` tries the filtered version |

The local Realtime tenant starts with the Free plan's caps (200 connections, 100 events/s); above 200 sockets every join after the 200th
is refused. To measure with Pro's caps, raise them in the LOCAL database (the container re-seeds them on restart, so do not restart it after):
`docker exec supabase_db_jchat-local psql -U supabase_admin -d postgres -c "update _realtime.tenants set max_concurrent_users=10000, max_events_per_second=2500, max_joins_per_second=2500, max_presence_events_per_second=1000, updated_at=now()"` and wait ~1 min.

## Later: the same tests against a cloud Supabase BRANCH (not tonight, not production)

1. Create a Supabase **branch** (preview) of the project from the dashboard or `supabase branches create`; it is an empty copy that
   replays the migrations. Never point this at the production project.
2. Take its API URL, anon key and JWT secret from the branch settings (the JWT secret is needed because tokens are minted in k6).
3. `lib/common.js` refuses everything that is not localhost on purpose. For the branch, copy the file, replace `assertLocal` with a check that
   the host ends in the branch's `*.supabase.co` ref, and pass `-e API_URL=https://<branch-ref>.supabase.co -e ANON_KEY=… -e JWT_SECRET=…`.
   Run `seed.sql` through the branch's SQL editor (it needs `auth.users` inserts, which the SQL editor allows).
4. Expect different numbers: the branch has its own compute size, connection pooler (use the pooler URL for PostgREST-heavy tests) and
   Realtime limits (concurrent connections, messages per second and joins per second depend on the plan). Check those limits first.
5. Delete the branch when done.

## Files

- `local-up.sh` — local stack + migration replay · `seed.sh`, `seed.sql` — test data · `run.sh`, `run-all.sh` — runners
- `run-sql-tests.sh` — runs `supabase/tests/*.sql` (helpers in `supabase/tests/_helpers.sql`)
- `scenarios/`, `lib/common.js` — k6 scripts · `summarize.py` — results → Markdown table
