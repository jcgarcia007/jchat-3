-- E6h · 307: comprobación posterior a aplicar la migración (solo lectura). Cada fila debe ser «t»; los md5 se comparan con los del informe.
select 'la regla de retención conoce adult_nudity y explicit' as comprobacion, pg_get_functiondef('public.report_in_hold(text,text,text,timestamptz,timestamptz)'::regprocedure) like '%adult_nudity%'
   and public.report_in_hold('resolved', 'explicit', 'no_action', now(), now()) and not public.report_in_hold('resolved', 'sexual_content', 'adult_nudity', now(), now())
   and public.report_in_hold('resolved', 'child_safety', 'adult_nudity', now(), now()) as ok
union all select 'trigger que limita adult_nudity', (select count(*) = 1 from pg_trigger where tgname = 'trg_reports_resolution_guard' and tgenabled = 'O')
union all select 'trigger de rechazo de fotos de Match (automático y manual)', pg_get_triggerdef((select oid from pg_trigger where tgname = 'trg_match_photo_auto_report')) like '%admin_minor%'
union all select 'cron evidence-release-adult-nudity, una sola vez', (select count(*) = 1 from cron.job where jobname = 'evidence-release-adult-nudity' and active)
union all select 'solo service_role libera evidencia', has_function_privilege('service_role', 'public.evidence_release_adult_nudity()', 'execute')
   and not has_function_privilege('authenticated', 'public.evidence_release_adult_nudity()', 'execute') and not has_function_privilege('anon', 'public.evidence_release_adult_nudity()', 'execute')
union all select 'match_report sigue siendo solo para sesiones', not has_function_privilege('anon', 'public.match_report(uuid,uuid,text,text)', 'execute') and has_function_privilege('authenticated', 'public.match_report(uuid,uuid,text,text)', 'execute');
select p.oid::regprocedure as funcion, md5(p.prosrc) as md5_prosrc from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public','private') and p.proname in ('storage_url_text','report_in_hold','admin_resolve_report','reports_adult_nudity_guard','retention_purge','evidence_release_adult_nudity','match_report','report_evidence_files','evidence_copy_done','match_photo_auto_report','chat_media_paths_in_use','reports_client_sanitize','match_resolve_report','tod_resolve_report','match_kick','report_platform_only','owner_platform_reports') order by 1;
-- Cierres sin fecha (debe ser 0)
select count(*) as cerrados_sin_fecha from public.reports where status in ('resolved', 'dismissed') and resolved_at is null;
-- Reportes ya resueltos como desnudo adulto que aún conservan copia con más de 7 días (debe ser 0)
select count(*) as copias_vencidas from public.reports where resolution = 'adult_nudity' and resolved_at < now() - interval '7 days 2 hours' and evidence <> '[]'::jsonb;
