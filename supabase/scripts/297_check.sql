-- Comprobación de la 297 (solo lectura). Cada fila debe salir con ok = t.
select 'resolve_venue_entry ya no compara la etiqueta' as check, pg_get_functiondef('public.resolve_venue_entry(text,text,text,text)'::regprocedure) !~ 'lower\(t\.label\)' as ok
union all
select 'identifica la mesa por su código', pg_get_functiondef('public.resolve_venue_entry(text,text,text,text)'::regprocedure) ~ 't\.short_code = lower\(btrim\(p_code\)\)'
union all
select 'sigue aplicando business_visible_to', pg_get_functiondef('public.resolve_venue_entry(text,text,text,text)'::regprocedure) ~ 'business_visible_to'
union all
select 'anon y authenticated pueden ejecutarla', has_function_privilege('anon', 'public.resolve_venue_entry(text,text,text,text)', 'execute') and has_function_privilege('authenticated', 'public.resolve_venue_entry(text,text,text,text)', 'execute')
union all
select 'código único por local', exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'tables_short_code_key' and indexdef ~* 'unique');
