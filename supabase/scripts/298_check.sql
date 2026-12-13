-- Comprobación de la 298 (solo lectura). Cada fila debe salir con ok = t.
select 'la regla existe y es interna' as check, to_regprocedure('public.table_is_visible(uuid)') is not null and not has_function_privilege('authenticated', 'public.table_is_visible(uuid)', 'execute') and not has_function_privilege('anon', 'public.table_is_visible(uuid)', 'execute') as ok
union all
select 'my_table_visibility solo con sesión', has_function_privilege('authenticated', 'public.my_table_visibility()', 'execute') and not has_function_privilege('anon', 'public.my_table_visibility()', 'execute')
union all
select 'update_my_settings admite las dos claves', pg_get_functiondef('public.update_my_settings(jsonb)'::regprocedure) ~ 'tableVisibility' and pg_get_functiondef('public.update_my_settings(jsonb)'::regprocedure) ~ 'tableDisclosureSeenAt'
union all
select 'guardia de settings en users', exists (select 1 from pg_trigger where tgname = 'trg_users_table_settings_guard' and tgrelid = 'public.users'::regclass and tgenabled = 'O')
union all
select 'set_my_table no ancla a dueño ni personal', pg_get_functiondef('public.set_my_table(text)'::regprocedure) ~ 'is_venue_staff'
union all
select 'la lista de presentes usa la regla', pg_get_functiondef('public.room_present_people(uuid)'::regprocedure) ~ 'table_is_visible'
union all
select 'set_my_table y update_my_settings siguen sin anon', not has_function_privilege('anon', 'public.set_my_table(text)', 'execute') and not has_function_privilege('anon', 'public.update_my_settings(jsonb)', 'execute');
