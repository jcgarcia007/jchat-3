-- 295_check.sql — comprueba (solo lectura, sirve en local y en producción) que 295 está aplicada. Todas las filas deben tener ok = t.
-- Uso: docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/295_check.sql
select 'regenerate_table_qr_token: SECURITY DEFINER con search_path fijo' as prueba,
       coalesce((select prosecdef and proconfig is not null from pg_proc where oid = to_regprocedure('public.regenerate_table_qr_token(uuid)')), false) as ok
union all select 'la ejecuta authenticated y no anon',
       coalesce(has_function_privilege('authenticated', to_regprocedure('public.regenerate_table_qr_token(uuid)'), 'execute')
                and not has_function_privilege('anon', to_regprocedure('public.regenerate_table_qr_token(uuid)'), 'execute'), false)
union all select 'el ayudante del código corto no lo ejecutan anon ni authenticated',
       coalesce(not has_function_privilege('authenticated', to_regprocedure('public.next_table_short_code(uuid)'), 'execute')
                and not has_function_privilege('anon', to_regprocedure('public.next_table_short_code(uuid)'), 'execute'), false)
union all select 'cambiar el QR de una sala queda registrado',
       coalesce((select prosrc like '%room_qr_regenerated%' from pg_proc where oid = to_regprocedure('public.regenerate_room_qr_token(uuid)')), false)
union all select 'regenerate_table_code y regenerate_room_qr_token siguen sin anon',
       not has_function_privilege('anon', 'public.regenerate_table_code(uuid)', 'execute')
       and not has_function_privilege('anon', 'public.regenerate_room_qr_token(uuid)', 'execute');
