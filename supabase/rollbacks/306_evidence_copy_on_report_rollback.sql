-- Reversión de la 306: quita la cola, sus triggers, políticas y cron, y devuelve user_held_evidence y chat_media_paths_in_use a la 305. No borra reportes,
-- copias de report-evidence ni archivos. Ejecútalo como una sola transacción (psql -1 -v ON_ERROR_STOP=1, o el SQL Editor).
-- ANTES de revertir, despliega la versión anterior de moderate-match-photo (si no, los originales explícitos se quedan).
do $$ begin
  if exists (select 1 from public.evidence_copy_queue) then
    raise exception 'quedan copias de evidencia pendientes: no se revierte hasta que la cola esté vacía';
  end if;
  if exists (select 1 from cron.job where jobname = 'evidence-copy-retry') then perform cron.unschedule('evidence-copy-retry'); end if;
end $$;
drop trigger if exists trg_match_photo_auto_report on public.match_photos;
drop trigger if exists trg_reports_enqueue_evidence on public.reports;
drop policy if exists "evidence pending delete" on storage.objects;
drop policy if exists "evidence pending update" on storage.objects;
create or replace function public.user_held_evidence(p_user uuid)
returns table (report_id uuid, content_type text, src_bucket text, src_path text)
language sql stable security definer set search_path = public, storage
as $$
  with held as (
    select r.id, r.content_type, r.snapshot, r.evidence
    from public.reports r
    where r.reported_user_id = p_user
      and r.snapshot is not null
      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
  ), refs as (
    select h.id, h.content_type, h.evidence, f.val
    from held h
    cross join lateral (
      select h.snapshot ->> 'media_url' as val
      union all select h.snapshot ->> 'voice_url'
      union all select h.snapshot ->> 'avatar_url'
      union all select e from jsonb_array_elements_text(
        case when jsonb_typeof(h.snapshot -> 'media_urls') = 'array' then h.snapshot -> 'media_urls' else '[]'::jsonb end) e
    ) f
    where f.val is not null and f.val <> ''
  ), parsed as (
    select refs.*, regexp_match(refs.val, '^https?://[^/]+/storage/v1/object/(?:public|sign|authenticated)/([^/?#]+)/([^?#]+)') as m
    from refs
  ), resolved as (
    select p.id, p.content_type, p.evidence,
           case when p.m is not null then p.m[1]
                when p.content_type = 'user' then 'avatars'
                when p.content_type = 'post' then 'profile-media'
                when p.content_type = 'story' then 'story-media'
                when p.content_type = 'dm_message' then 'dm-media'
                when p.content_type = 'message' then case when p.val like 'room/%' then 'voice-notes' else 'post-media' end
           end as b,
           case when p.m is not null then p.m[2] else p.val end as pth
    from parsed p
  )
  , direct as (
    select x.id, x.content_type, x.b, x.pth
    from resolved x
    where x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media', 'dm-media', 'voice-notes')
      and exists (select 1 from storage.objects o where o.bucket_id = x.b and o.name = x.pth)
      and exists (select 1 from public.storage_user_object_paths(p_user) s where s.bucket_id = x.b and s.name = x.pth)
      and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth)
  ),
  -- Red de seguridad (305): un reporte AUTOMÁTICO de foto de DM anterior a la 305 no lleva la ruta (solo conversation_id y la marca 'media'):
  -- se copian todos los archivos de dm-media de esa persona en esa conversación (conservador). Cada reporte en hold lleva su propia copia (el destino lleva el id del reporte).
  legacy as (
    select l.id, l.content_type, l.conv, l.evidence
    from (
      select r.id, r.content_type, r.evidence, r.created_at, r.snapshot ->> 'conversation_id' as conv
      from public.reports r
      where r.reported_user_id = p_user
        and r.content_type = 'dm_message'
        and r.snapshot is not null
        and (r.snapshot -> 'media') is not null
        and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url', '') = ''
        and (r.snapshot ->> 'conversation_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
    ) l
  ), net as (
    select l.id, l.content_type, 'dm-media'::text as b, s.name as pth
    from legacy l
    join public.storage_user_object_paths(p_user) s on s.bucket_id = 'dm-media' and split_part(s.name, '/', 1) = lower(l.conv)
    where not exists (select 1 from jsonb_array_elements(l.evidence) ev where ev ->> 'src_bucket' = 'dm-media' and ev ->> 'src_path' = s.name)
  )
  select distinct u.id, u.content_type, u.b, u.pth
  from (select * from direct union all select * from net) u
  order by 1, 3, 4;
$$;

create or replace function public.chat_media_paths_in_use(p_bucket text, p_paths text[])
returns setof text
language sql stable security definer set search_path = public
as $$
  select distinct u.p
  from (
    select substring(m.media_url from '/post-media/(.+)$') as p
      from public.messages m where p_bucket = 'post-media' and m.media_url like '%/post-media/%'
    union all
    select substring(x from '/post-media/(.+)$')
      from public.posts po cross join lateral unnest(po.media_urls) x where p_bucket = 'post-media' and x like '%/post-media/%'
    union all
    select m.media_url from public.messages m where p_bucket = 'voice-notes' and m.media_url = any (p_paths)
    union all
    select m.media_url from public.dm_messages m where p_bucket = 'dm-media' and m.media_url = any (p_paths)
    union all
    select m.voice_url from public.dm_messages m where p_bucket = 'dm-media' and m.voice_url = any (p_paths)
    union all
    select p from unnest(p_paths) p
     where exists (select 1 from public.reports r
                    where r.snapshot is not null
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
                      and strpos(r.snapshot::text, p) > 0)
    union all
    -- Reporte automático de la moderación de fotos de DM (dm_photo_set_verdict): su snapshot lleva conversation_id pero NO la ruta. Mientras esté en hold
    -- se conserva toda la carpeta de esa conversación en dm-media (conservador; revisión independiente E6e, hallazgo 1).
    select p from unnest(p_paths) p
     where p_bucket = 'dm-media'
       and exists (select 1 from public.reports r
                    where r.content_type = 'dm_message'
                      and r.snapshot is not null
                      and r.snapshot ->> 'conversation_id' = split_part(p, '/', 1)
                      and (r.snapshot -> 'media') is not null  -- reporte automático anterior a la 305 (solo conversation_id)
                      and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url') is null  -- con ruta (usuario o 305) retiene solo su archivo
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at))
  ) u
  where u.p = any (p_paths);
$$;
drop function if exists public.match_photo_auto_report();
drop function if exists public.reports_enqueue_evidence();
drop function if exists public.report_evidence_files(uuid);
drop function if exists public.evidence_copy_retry();
drop function if exists public.evidence_copy_done(uuid, jsonb);
drop function if exists private.evidence_pending(text, text);
drop function if exists private.storage_url_text(text);
drop table if exists public.evidence_copy_queue;
revoke all on function public.user_held_evidence(uuid) from public, anon, authenticated;
grant execute on function public.user_held_evidence(uuid) to service_role;
revoke all on function public.chat_media_paths_in_use(text, text[]) from public, anon, authenticated;
grant execute on function public.chat_media_paths_in_use(text, text[]) to service_role;
