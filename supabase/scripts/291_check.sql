-- 291_check.sql — comprobación LOCAL de la migración 291 ya aplicada (estructura y permisos; el comportamiento está en supabase/tests/15_people_gallery.sql).
-- Uso: docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/291_check.sql     SOLO base local. No escribe nada.
select n, prueba, ok from (values
  (1, 'tabla venue_table_seats existe', to_regclass('public.venue_table_seats') is not null),
  (2, 'RLS activada en venue_table_seats', (select relrowsecurity from pg_class where oid = 'public.venue_table_seats'::regclass)),
  (3, 'authenticated sin permisos sobre la tabla', not has_table_privilege('authenticated', 'public.venue_table_seats', 'select') and not has_table_privilege('authenticated', 'public.venue_table_seats', 'insert')),
  (4, 'anon sin permisos sobre la tabla', not has_table_privilege('anon', 'public.venue_table_seats', 'select')),
  (5, 'las 4 funciones son SECURITY DEFINER con search_path vacío', (select count(*) = 4 from pg_proc where oid in ('public.set_my_table(text)'::regprocedure, 'public.clear_my_table(uuid)'::regprocedure, 'public.room_present_people(uuid)'::regprocedure, 'public.room_present_users(uuid)'::regprocedure) and prosecdef and proconfig @> array['search_path=""'])),
  (6, 'authenticated ejecuta las 4', has_function_privilege('authenticated', 'public.set_my_table(text)', 'execute') and has_function_privilege('authenticated', 'public.clear_my_table(uuid)', 'execute') and has_function_privilege('authenticated', 'public.room_present_people(uuid)', 'execute') and has_function_privilege('authenticated', 'public.room_present_users(uuid)', 'execute')),
  (7, 'anon no ejecuta ninguna', not has_function_privilege('anon', 'public.set_my_table(text)', 'execute') and not has_function_privilege('anon', 'public.clear_my_table(uuid)', 'execute') and not has_function_privilege('anon', 'public.room_present_people(uuid)', 'execute') and not has_function_privilege('anon', 'public.room_present_users(uuid)', 'execute')),
  (8, 'room_present_users conserva firma y columnas', pg_get_function_result('public.room_present_users(uuid)'::regprocedure) = 'TABLE(id uuid, username text, display_name text, avatar_url text)'),
  (9, 'room_present_people devuelve id, username, display_name, avatar_url, table_label', pg_get_function_result('public.room_present_people(uuid)'::regprocedure) = 'TABLE(id uuid, username text, display_name text, avatar_url text, table_label text)'),
  (10, 'room_present_users delega en room_present_people', pg_get_functiondef('public.room_present_users(uuid)'::regprocedure) like '%room_present_people%'),
  (11, 'FK con cascade a users, businesses y tables', (select count(*) = 3 from pg_constraint where conrelid = 'public.venue_table_seats'::regclass and contype = 'f' and confdeltype = 'c')),
  (12, 'una sola sobrecarga de cada función', (select count(*) = 4 from pg_proc where pronamespace = 'public'::regnamespace and proname in ('set_my_table', 'clear_my_table', 'room_present_people', 'room_present_users')))
) as c(n, prueba, ok) order by n;
