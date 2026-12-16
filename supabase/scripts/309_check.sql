-- E6k · 309: comprobación (solo lectura). Cada fila debe ser «t».
-- ANTES de aplicar: la primera consulta debe devolver el md5 de la 307.  DESPUÉS: las tres filas en «t».
select 'md5 actual de evidence_copy_done' as comprobacion, md5(prosrc) as valor from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
select 'evidence_copy_done es la de la 309' as comprobacion, md5(prosrc) = '50ccb5b739b3fe02c1ea0dae1d0b26d0' as ok from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure
union all select 'solo service_role puede ejecutarla', has_function_privilege('service_role', 'public.evidence_copy_done(uuid,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.evidence_copy_done(uuid,jsonb)', 'execute') and not has_function_privilege('anon', 'public.evidence_copy_done(uuid,jsonb)', 'execute')
union all select 'security definer con search_path vacío', prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
-- Seguimiento (debe estar vacío; si no, hay originales que se conservaron porque el recorrido no terminó):
select created_at, detail from public.security_logs where action = 'evidence_orphan_check_unfinished' order by created_at desc limit 20;
