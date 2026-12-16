-- Rollback de la 312: quita los disparadores y deja report_evidence_files como la 307. La protección de los archivos ajenos (310) se queda, para que
-- las copias ya encoladas no puedan borrar nada de otra persona. No toca datos ni las copias ya hechas. Repetible.
drop trigger if exists trg_publish_media_source_guard on public.posts;
drop trigger if exists trg_publish_media_source_guard on public.stories;
drop trigger if exists trg_publish_media_source_guard on public.users;
CREATE OR REPLACE FUNCTION public.report_evidence_files(p_report uuid)
 RETURNS TABLE(bucket text, path text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'storage'
AS $function$
  with r as (
    select * from public.reports x
    where x.id = p_report and x.reported_user_id is not null and x.snapshot is not null
      and public.report_in_hold(x.status, x.reason, x.resolution, x.resolved_at, x.created_at)
  ), refs as (
    select r.content_type, r.evidence, r.reported_user_id::text as uid, f.val
    from r
    cross join lateral (
      select r.snapshot ->> 'media_url' as val
      union all select r.snapshot ->> 'voice_url'
      union all select r.snapshot ->> 'avatar_url'
      union all select e from jsonb_array_elements_text(
        case when jsonb_typeof(r.snapshot -> 'media_urls') = 'array' then r.snapshot -> 'media_urls' else '[]'::jsonb end) e
    ) f
    where f.val is not null and f.val <> ''
  ), sized as (
    select refs.*, sum(length(split_part(split_part(refs.val, '?', 1), '#', 1))) over (order by length(split_part(split_part(refs.val, '?', 1), '#', 1)), refs.val rows unbounded preceding) as used
    from refs
  ), parsed as (
    select sized.content_type, sized.evidence, sized.uid, sized.val,
           regexp_match(case when sized.used <= 1000000 then private.storage_url_text(sized.val) else sized.val end, 'storage/v1/(?:object|render/image)/(?:public|sign|authenticated)/([^/]+)/(.+)$', 'i') as m
    from sized
  ), resolved as (
    select p.content_type, p.evidence, p.uid,
           case when p.m is not null then p.m[1]
                when p.content_type = 'user' then 'avatars'
                when p.content_type = 'post' then 'profile-media'
                when p.content_type = 'story' then 'story-media'
                when p.content_type = 'dm_message' then 'dm-media'
                when p.content_type in ('match_photo', 'match') then 'match-photos'
                when p.content_type = 'message' then case when p.val like 'room/%' then 'voice-notes' else 'post-media' end
           end as b,
           case when p.m is not null then p.m[2] else p.val end as pth
    from parsed p
    union all
    select p.content_type, p.evidence, p.uid, lit.m[1], lit.m[2]
    from parsed p
    cross join lateral (select regexp_match(p.val, '^https?://[^/]+/storage/v1/object/(?:public|sign|authenticated)/([^/?#]+)/([^?#]+)') as m) lit
    where lit.m is not null
  )
  select distinct x.b, x.pth
  from resolved x
  where (x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media', 'dm-media', 'voice-notes')
         or (x.b = 'match-photos' and x.content_type in ('match_photo', 'match')))
    and exists (select 1 from storage.objects o where o.bucket_id = x.b and o.name = x.pth)
    and case x.b  -- el archivo es de la persona reportada (mismas formas de ruta que storage_user_object_paths)
          when 'dm-media' then split_part(x.pth, '/', 2) = x.uid
          when 'voice-notes' then split_part(x.pth, '/', 1) = 'room' and split_part(x.pth, '/', 3) = x.uid
          else split_part(x.pth, '/', 1) = x.uid
        end
    and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth);
$function$;

drop function if exists private.publish_media_source_guard();
drop function if exists private.media_url_is_own(text, uuid);
