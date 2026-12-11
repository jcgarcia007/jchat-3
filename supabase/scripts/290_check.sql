-- 290_check.sql — prueba LOCAL de la migración 290 (quitar set_table_subchat(uuid, boolean)). SOLO base local: crea y borra datos de prueba.
-- Uso:  docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/290_check.sql   (o psql con --db-url local)
-- Necesita 290 YA aplicada (la parte "antes de 290" —el error de PostgREST— está documentada en el informe y se prueba por /rest/v1/rpc).
-- Todas las filas del resultado final deben tener ok = t. Ids fijos 'e9000000-…'; el bloque final borra todo lo creado.

-- ── 0. DATOS DE PRUEBA (idempotente) ───────────────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('e9000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'r1-owner@r1-test.invalid', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now()),
  ('e9000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'r1-other@r1-test.invalid', now(), '{"provider":"email","providers":["email"]}', '{}', now(), now())
on conflict (id) do nothing;
insert into public.users (id, username, display_name, language, onboarding_completed, birth_year, age_confirmed_at, terms_accepted_at, terms_version, is_test) values
  ('e9000000-0000-4000-8000-000000000001', 'r1owner', 'R1 Owner', 'en', true, 1990, now(), now(), 'test', true),
  ('e9000000-0000-4000-8000-000000000002', 'r1other', 'R1 Other', 'en', true, 1990, now(), now(), 'test', true)
on conflict (id) do nothing;
update public.users set plan = 'business', plan_status = 'active' where id = 'e9000000-0000-4000-8000-000000000001';
insert into public.businesses (id, owner_id, name, slug, subdomain, category, address, city, state, country, lat, lng, geofence_radius_m, is_active, is_verified, status, verified_at)
select 'e9000000-0000-4000-8000-0000000000b1', 'e9000000-0000-4000-8000-000000000001', 'R1 Test Venue', 'r1-test-venue', 'r1-test-venue', 'restaurant',
       '1 Test St', 'Miami', 'FL', 'US', 25.76, -80.19, 50, true, true, 'verified', now()
where not exists (select 1 from public.businesses where id = 'e9000000-0000-4000-8000-0000000000b1');
insert into public.rooms (id, business_id, name, is_main, chat_theme_id, slug)
values ('e9000000-0000-4000-8000-0000000000a1', 'e9000000-0000-4000-8000-0000000000b1', 'Main Room', true, 1, 'r1-test-venue-main')
on conflict (id) do nothing;
insert into public.tables (id, business_id, label, seats, sort, is_active) values
  ('e9000000-0000-4000-8000-0000000000c1', 'e9000000-0000-4000-8000-0000000000b1', 'VIP', 4, 1, true),
  ('e9000000-0000-4000-8000-0000000000c2', 'e9000000-0000-4000-8000-0000000000b1', 'Bar', 4, 2, true),
  ('e9000000-0000-4000-8000-0000000000c3', 'e9000000-0000-4000-8000-0000000000b1', 'skank', 4, 3, true)
on conflict (id) do nothing;
update public.tables set room_id = null where business_id = 'e9000000-0000-4000-8000-0000000000b1';
delete from public.rooms where business_id = 'e9000000-0000-4000-8000-0000000000b1' and is_main = false;

-- ── 1. ESTADO: queda exactamente una set_table_subchat y authenticated puede ejecutarla ────────────────────────
create temp table chk (n int, prueba text, esperado text, obtenido text, ok boolean);
grant all on chk to public;
insert into chk
select 1, 'una sola set_table_subchat en public', '1', count(*)::text, count(*) = 1
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'set_table_subchat';
insert into chk
select 2, 'la que queda es (uuid, boolean, text)', 'set_table_subchat(uuid,boolean,text)', p.oid::regprocedure::text, p.oid::regprocedure::text = 'set_table_subchat(uuid,boolean,text)'
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'set_table_subchat';
insert into chk values (3, 'authenticated EXECUTE', 't', has_function_privilege('authenticated', 'public.set_table_subchat(uuid, boolean, text)', 'execute')::text, has_function_privilege('authenticated', 'public.set_table_subchat(uuid, boolean, text)', 'execute'));
insert into chk values (4, 'anon sin EXECUTE', 'f', has_function_privilege('anon', 'public.set_table_subchat(uuid, boolean, text)', 'execute')::text, not has_function_privilege('anon', 'public.set_table_subchat(uuid, boolean, text)', 'execute'));
insert into chk values (5, 'service_role EXECUTE', 't', has_function_privilege('service_role', 'public.set_table_subchat(uuid, boolean, text)', 'execute')::text, has_function_privilege('service_role', 'public.set_table_subchat(uuid, boolean, text)', 'execute'));

-- ── 2. COMPORTAMIENTO como dueño (llamada con dos argumentos con nombre, igual que el panel) ───────────────────
do $$
declare
  v_r1 uuid; v_r2 uuid; v_off uuid; v_t uuid := 'e9000000-0000-4000-8000-0000000000c1';
  v_main uuid := 'e9000000-0000-4000-8000-0000000000a1';
  v_name text; v_parent uuid; v_active boolean; v_link uuid; v_err text;
begin
  perform set_config('request.jwt.claims', '{"sub":"e9000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
  set local role authenticated;
  v_r1 := public.set_table_subchat(p_table_id => v_t, p_enable => true);
  reset role;
  select name, parent_room_id, is_active into v_name, v_parent, v_active from public.rooms where id = v_r1;
  select room_id into v_link from public.tables where id = v_t;
  insert into chk values (10, 'dueño crea la sala (2 args con nombre)', 'sala no nula', coalesce(v_r1::text, 'null'), v_r1 is not null);
  insert into chk values (11, 'sala con el nombre de la etiqueta', 'VIP', v_name, v_name = 'VIP');
  insert into chk values (12, 'sala hija de la principal y activa', 'true/true', (v_parent = v_main)::text || '/' || v_active::text, v_parent = v_main and v_active);
  insert into chk values (13, 'tables.room_id enlazado', v_r1::text, coalesce(v_link::text, 'null'), v_link = v_r1);

  set local role authenticated;
  v_r2 := public.set_table_subchat(p_table_id => v_t, p_enable => true);
  reset role;
  insert into chk values (14, 'segunda llamada devuelve la misma sala', v_r1::text, v_r2::text, v_r2 = v_r1);
  insert into chk values (15, 'no se duplica la sala', '1', (select count(*) from public.rooms where business_id = 'e9000000-0000-4000-8000-0000000000b1' and parent_room_id = v_main)::text,
    (select count(*) from public.rooms where business_id = 'e9000000-0000-4000-8000-0000000000b1' and parent_room_id = v_main) = 1);

  set local role authenticated;
  v_off := public.set_table_subchat(p_table_id => v_t, p_enable => false);
  reset role;
  select is_active into v_active from public.rooms where id = v_r1;
  select room_id into v_link from public.tables where id = v_t;
  insert into chk values (16, 'p_enable false: devuelve null, sala inactiva, mesa desenlazada', 'null/false/null', coalesce(v_off::text, 'null') || '/' || v_active::text || '/' || coalesce(v_link::text, 'null'),
    v_off is null and v_active = false and v_link is null);

  -- NOT_ALLOWED: usuario que no es dueño
  begin
    perform set_config('request.jwt.claims', '{"sub":"e9000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
    set local role authenticated;
    perform public.set_table_subchat(p_table_id => v_t, p_enable => true);
    reset role;
    v_err := 'sin error';
  exception when others then
    reset role;
    v_err := sqlerrm;
  end;
  insert into chk values (20, 'no dueño → NOT_ALLOWED', 'NOT_ALLOWED', v_err, v_err = 'NOT_ALLOWED');

  -- anon no puede ejecutarla
  begin
    set local role anon;
    perform public.set_table_subchat(p_table_id => v_t, p_enable => true);
    reset role;
    v_err := 'sin error';
  exception when others then
    reset role;
    v_err := sqlerrm;
  end;
  insert into chk values (21, 'anon → permiso denegado', 'permission denied…', v_err, v_err like 'permission denied for function set_table_subchat%');

  -- G. filtro de palabras (259): etiqueta no permitida rechazada al crear el subchat
  begin
    perform set_config('request.jwt.claims', '{"sub":"e9000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
    set local role authenticated;
    perform public.set_table_subchat(p_table_id => 'e9000000-0000-4000-8000-0000000000c3', p_enable => true);
    reset role;
    v_err := 'sin error';
  exception when others then
    reset role;
    v_err := sqlerrm;
  end;
  insert into chk values (30, 'etiqueta no permitida → message_not_allowed', 'message_not_allowed', v_err, v_err = 'message_not_allowed');
  insert into chk values (31, 'esa mesa queda sin sala', '0', (select count(*) from public.rooms where name = 'skank')::text, (select count(*) from public.rooms where name = 'skank') = 0);
end $$;

select n, prueba, esperado, obtenido, ok from chk order by n;
select bool_and(ok) as todo_ok from chk;

-- ── 3. LIMPIEZA de los datos de prueba (solo local) ─────────────────────────────────────────────────────────────
update public.tables set room_id = null where business_id = 'e9000000-0000-4000-8000-0000000000b1';
delete from public.rooms where business_id = 'e9000000-0000-4000-8000-0000000000b1';
delete from public.tables where business_id = 'e9000000-0000-4000-8000-0000000000b1';
delete from public.businesses where id = 'e9000000-0000-4000-8000-0000000000b1';
delete from public.users where id in ('e9000000-0000-4000-8000-000000000001', 'e9000000-0000-4000-8000-000000000002');
delete from auth.users where id in ('e9000000-0000-4000-8000-000000000001', 'e9000000-0000-4000-8000-000000000002');
