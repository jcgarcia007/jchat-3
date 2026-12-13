-- Comprobación de la 299 (solo lectura). Cada fila debe salir con ok = t.
select 'tabla de vistas con RLS y sin permisos directos' as check, (select relrowsecurity from pg_class where oid = 'public.venue_room_views'::regclass) and not has_table_privilege('authenticated', 'public.venue_room_views', 'select') and not has_table_privilege('authenticated', 'public.venue_room_views', 'insert') and not has_table_privilege('anon', 'public.venue_room_views', 'select') as ok
union all
select 'las tres funciones: con sesión sí, anon no', has_function_privilege('authenticated', 'public.room_people_tables(uuid)', 'execute') and has_function_privilege('authenticated', 'public.touch_room_view(uuid)', 'execute') and has_function_privilege('authenticated', 'public.clear_room_view()', 'execute')
  and not has_function_privilege('anon', 'public.room_people_tables(uuid)', 'execute') and not has_function_privilege('anon', 'public.touch_room_view(uuid)', 'execute') and not has_function_privilege('anon', 'public.clear_room_view()', 'execute')
union all
select 'marcar y listar exigen can_access_room', pg_get_functiondef('public.touch_room_view(uuid)'::regprocedure) ~ 'can_access_room' and pg_get_functiondef('public.room_people_tables(uuid)'::regprocedure) ~ 'can_access_room'
union all
select 'la lista usa la regla de la 298', pg_get_functiondef('public.room_people_tables(uuid)'::regprocedure) ~ 'table_is_visible'
union all
select 'room_present_people no usa las vistas', pg_get_functiondef('public.room_present_people(uuid)'::regprocedure) !~ 'venue_room_views';
