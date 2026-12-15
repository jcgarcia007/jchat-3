-- Comprobación de la 303 (solo lectura). Cada fila debe salir con ok = t.
select 'solo authenticated' as check,
  has_function_privilege('authenticated', 'public.leave_venue(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.leave_venue(uuid)', 'execute') as ok
union all
select 'security definer con search_path vacío', (select p.prosecdef and p.proconfig = array['search_path=""']
  from pg_proc p where p.oid = 'public.leave_venue(uuid)'::regprocedure);
