-- E6k · 309: comprobación (solo lectura). Cada fila debe ser «t».
-- ANTES de aplicar: la primera consulta debe devolver el md5 de la 307.  DESPUÉS: las tres filas en «t».
select 'md5 actual de evidence_copy_done' as comprobacion, md5(prosrc) as valor from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
select 'evidence_copy_done es la de la 309' as comprobacion, md5(prosrc) = '1da68124331e5da1178578108b00efa3' as ok from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure
union all select 'solo service_role puede ejecutarla', has_function_privilege('service_role', 'public.evidence_copy_done(uuid,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.evidence_copy_done(uuid,jsonb)', 'execute') and not has_function_privilege('anon', 'public.evidence_copy_done(uuid,jsonb)', 'execute')
union all select 'security definer con search_path vacío', prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = 'public.evidence_copy_done(uuid,jsonb)'::regprocedure;
-- Seguimiento (debe estar vacío; si no, hay originales que se conservaron porque el recorrido no terminó):
select created_at, detail from public.security_logs where action = 'evidence_orphan_check_unfinished' order by created_at desc limit 20;
-- Originales de contenido reportado y ya borrado que siguen en Storage (candidatos: alguno puede estar en uso legítimo en otro sitio). No depende
-- del registro, que se purga a los 90 días.
select e ->> 'src_bucket' as bucket, count(distinct e ->> 'src_path') as originales_retenidos
  from public.reports r cross join jsonb_array_elements(r.evidence) e
  join storage.objects o on o.bucket_id = e ->> 'src_bucket' and o.name = e ->> 'src_path'
 where r.content_id is not null and case r.content_type
    when 'post' then not exists (select 1 from public.posts x where x.id = r.content_id)
    when 'message' then not exists (select 1 from public.messages x where x.id = r.content_id)
    when 'dm_message' then not exists (select 1 from public.dm_messages x where x.id = r.content_id)
    when 'story' then not exists (select 1 from public.stories x where x.id = r.content_id)
    else false end
 group by 1 order by 1;
