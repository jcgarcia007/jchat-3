-- Comprobación de la 307 (solo lectura). Cada fila debe salir con ok = t.
select 'tabla de contadores con RLS y sin acceso desde la app' as check,
  (select relrowsecurity from pg_class where oid = 'public.rate_limit_counters'::regclass)
  and not has_table_privilege('authenticated', 'public.rate_limit_counters', 'select')
  and not has_table_privilege('anon', 'public.rate_limit_counters', 'select') as ok
union all
select 'rate_limit_hit solo para el servidor',
  not has_function_privilege('authenticated', 'public.rate_limit_hit(text,integer,integer)', 'execute')
  and not has_function_privilege('anon', 'public.rate_limit_hit(text,integer,integer)', 'execute')
union all
select '10 triggers a_rate_limit_* (messages, dm_messages, comments, follows, reports)',
  (select count(*) from pg_trigger where tgname like 'a_rate_limit_%' and not tgisinternal) = 10
union all
select 'md5 rate_limit_hit = 379b9f9220918f9e849c25f64777d0ee',
  (select md5(prosrc) from pg_proc where oid = 'public.rate_limit_hit(text,integer,integer)'::regprocedure) = '379b9f9220918f9e849c25f64777d0ee'
union all
select 'md5 rate_limit_trigger = 751484c4b3590920c0c2ca1eb002df99',
  (select md5(prosrc) from pg_proc where oid = 'public.rate_limit_trigger()'::regprocedure) = '751484c4b3590920c0c2ca1eb002df99';
