-- E6m · 314: precheck y comprobación (solo lectura).
-- ANTES: md5 de partida report_content f825265f670c8e78a20d8cc2d146fa4c, report_evidence_files b187e6f9325ecdba5061ccbd7cbb42e9.
select proname, md5(prosrc) from pg_proc where proname in ('report_content', 'report_evidence_files') order by 1;
-- Reportes de perfil ya creados y todavía en hold cuya persona tiene portada (su snapshot no la guardó y la 314 no los rellena).
select count(*) as reportes_de_perfil_sin_portada
  from public.reports r join public.users u on u.id = r.reported_user_id
 where r.content_type = 'user' and r.snapshot is not null and not (r.snapshot ? 'cover_url') and u.cover_url is not null
   and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at);
-- DESPUÉS: debe dar t
select 'snapshot y copia leen la portada' as comprobacion, count(*) = 2 as ok from pg_proc where proname in ('report_content', 'report_evidence_files') and prosrc like '%cover_url%';
select 'md5' as comprobacion, proname, md5(prosrc) from pg_proc where proname in ('report_content', 'report_evidence_files') order by 2;
