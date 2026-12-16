-- E6l · 310: precheck y comprobación (solo lectura).
-- ANTES: md5 de partida: evidence_copy_done 1da68124331e5da1178578108b00efa3 (309) · evidence_release_adult_nudity bfd7affddf42cb5966512b255cef8bfb (307).
select proname, md5(prosrc) from pg_proc where proname in ('evidence_copy_done', 'evidence_release_adult_nudity') order by 1;
-- Originales ya retenidos (contenido reportado y borrado, archivo aún en Storage). El barrido los recoge solo.
select o.bucket_id as bucket, count(distinct o.name) as originales_retenidos
  from public.reports r cross join jsonb_array_elements(r.evidence) e
  join storage.objects o on o.bucket_id = e ->> 'src_bucket' and o.name = e ->> 'src_path'
 where r.content_id is not null and o.bucket_id in ('post-media', 'profile-media', 'voice-notes', 'dm-media') and case r.content_type
    when 'post' then not exists (select 1 from public.posts x where x.id = r.content_id)
    when 'message' then not exists (select 1 from public.messages x where x.id = r.content_id)
    when 'dm_message' then not exists (select 1 from public.dm_messages x where x.id = r.content_id)
    when 'story' then not exists (select 1 from public.stories x where x.id = r.content_id)
    else false end
 group by 1 order by 1;
-- DESPUÉS: deben dar t
select 'cron del barrido' as comprobacion, count(*) = 1 as ok from cron.job where jobname = 'evidence-orphan-sweep' and active;
select 'tabla privada con RLS' as comprobacion, relrowsecurity as ok from pg_class where oid = 'private.orphan_file_checks'::regclass;
select 'solo el cron ejecuta el barrido' as comprobacion, not has_function_privilege('authenticated', 'public.evidence_orphan_sweep()', 'execute') and not has_function_privilege('service_role', 'public.evidence_orphan_sweep()', 'execute') as ok;
select 'md5' as comprobacion, proname, md5(prosrc) from pg_proc where proname in ('evidence_copy_done', 'evidence_orphan_sweep', 'evidence_release_adult_nudity', 'may_delete_original') order by 2;
-- Seguimiento: qué ha decidido el barrido
select bucket, unused_at is not null as libre, count(*) from private.orphan_file_checks group by 1, 2 order by 1, 2;
