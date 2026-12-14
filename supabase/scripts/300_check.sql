-- Comprobación de la 300 (solo lectura). Cada fila debe salir con ok = t.
select 'el guardián mantiene el «apagado»' as check, pg_get_functiondef('public.guard_table_settings()'::regprocedure) ~ 'old\.settings ->> ''tableVisibility'' = ''off''' as ok
union all
select 'la guardia sigue puesta en users', exists (select 1 from pg_trigger where tgname = 'trg_users_table_settings_guard' and tgrelid = 'public.users'::regclass and tgenabled = 'O')
union all
select 'touch_room_view caduca a los 2 minutos', pg_get_functiondef('public.touch_room_view(uuid)'::regprocedure) ~ '2 minutes' and pg_get_functiondef('public.touch_room_view(uuid)'::regprocedure) !~ '3 minutes'
union all
select 'room_people_tables caduca a los 2 minutos', pg_get_functiondef('public.room_people_tables(uuid)'::regprocedure) ~ '2 minutes' and pg_get_functiondef('public.room_people_tables(uuid)'::regprocedure) !~ '3 minutes'
union all
select 'mismos permisos: con sesión sí, anónimo no', has_function_privilege('authenticated', 'public.touch_room_view(uuid)', 'execute') and not has_function_privilege('anon', 'public.touch_room_view(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.room_people_tables(uuid)', 'execute') and not has_function_privilege('anon', 'public.room_people_tables(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.guard_table_settings()', 'execute');
