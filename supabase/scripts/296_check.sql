-- Comprobación de la 296 (solo lectura). Cada fila debe salir con ok = t.
select 'can_access_room mira cualquier sala activa del local' as check, pg_get_functiondef('public.can_access_room(uuid)'::regprocedure) ~ 'pr\.business_id = r\.business_id' as ok
union all
select 'vetado de la principal = fuera del local', pg_get_functiondef('public.can_access_room(uuid)'::regprocedure) ~ 'm\.parent_room_id is null'
union all
select 'las salas con contraseña siguen pidiendo room_members', pg_get_functiondef('public.can_access_room(uuid)'::regprocedure) ~ 'public\.room_members'
union all
select 'SECURITY DEFINER, STABLE y search_path vacío', (select prosecdef and provolatile = 's' and proconfig @> array['search_path=""'] from pg_proc where oid = 'public.can_access_room(uuid)'::regprocedure)
union all
select 'authenticated puede ejecutarla y anon no', has_function_privilege('authenticated', 'public.can_access_room(uuid)', 'execute') and not has_function_privilege('anon', 'public.can_access_room(uuid)', 'execute')
union all
select 'índice de presencia por persona', exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'idx_room_geo_presence_user_expires');
