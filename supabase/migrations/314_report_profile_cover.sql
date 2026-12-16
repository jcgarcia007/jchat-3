-- E6m · 314: al reportar un perfil, la portada entra en el snapshot y se copia como evidencia, con las mismas reglas que el avatar (carpeta propia;
-- ajena solo en bucket público). Lo demás que depende del snapshot (copia al borrar la cuenta, protección mientras la copia está pendiente, barrido)
-- ya parte de report_evidence_files o de la cola, así que la incluye sin cambios. Requiere la 312. No destructiva y repetible.
-- OJO: volver a ejecutar la 312 quita la portada de report_evidence_files; después hay que volver a ejecutar esta.
set local lock_timeout = '5s';

CREATE OR REPLACE FUNCTION public.report_content(p_content_type text, p_content_id uuid, p_reason text, p_details text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_reported uuid;
  v_business uuid;
  v_venue uuid;
  v_snapshot jsonb;
  v_existing uuid;
  v_id uuid;
  v_details text := nullif(left(trim(coalesce(p_details, '')), 1000), '');
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_content_type not in ('user','post','comment','message','dm_message','story','review') then
    raise exception 'invalid_content_type' using errcode = '22023';
  end if;
  if p_reason not in ('spam','harassment','hate','threat_violence','sexual_content','child_safety','impersonation','copyright','other') then
    raise exception 'invalid_reason' using errcode = '22023';
  end if;
  if p_reason = 'other' and v_details is null then raise exception 'details_required' using errcode = '22023'; end if;
  if p_content_id is null then raise exception 'not_found' using errcode = 'P0002'; end if;

  if p_content_type = 'user' then
    -- 282: the profile itself is public (view public_profiles); someone who blocked the reporter is out, unless they share a DM.
    select u.id, jsonb_build_object('display_name', u.display_name, 'username', u.username, 'avatar_url', u.avatar_url, 'cover_url', u.cover_url)  -- 314: la portada también
      into v_reported, v_snapshot from public.users u
     where u.id = p_content_id
       and (not exists (select 1 from public.blocks k where k.blocker_id = u.id and k.blocked_id = v_uid)
            or exists (select 1 from public.dm_conversations c
                        where c.user_a = least(v_uid, u.id) and c.user_b = greatest(v_uid, u.id)));
  elsif p_content_type = 'post' then
    -- 282: only a post the reporter can see (same rules as posts_read / posts_read_business / "posts: hide hidden")
    select p.user_id, p.business_id, jsonb_build_object('caption', p.caption, 'media_urls', p.media_urls, 'created_at', p.created_at)
      into v_reported, v_business, v_snapshot from public.posts p
     where p.id = p_content_id
       and (p.hidden_at is null or p.user_id = v_uid or public.is_platform_admin())
       and not public.is_blocked(v_uid, p.user_id)
       and ((public.can_view_user_content(v_uid, p.user_id, 'whoSeesMyPosts')
             and (p.user_id = v_uid or not public.is_private_account(p.user_id)
                  or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = p.user_id)))
            or (p.business_id is not null
                and exists (select 1 from public.businesses b where b.id = p.business_id and b.status = 'verified')));
  elsif p_content_type = 'comment' then
    -- 282: only a comment the reporter can see (comments_read on a visible post, not hidden, no block with its author)
    select c.user_id, jsonb_build_object('body', c.body, 'post_id', c.post_id, 'created_at', c.created_at)
      into v_reported, v_snapshot
      from public.comments c join public.posts p on p.id = c.post_id
     where c.id = p_content_id
       and (c.hidden_at is null or c.user_id = v_uid or public.is_platform_admin())
       and not public.is_blocked(v_uid, c.user_id)
       and (c.user_id = v_uid
            or (public.can_view_user_content(v_uid, p.user_id, 'whoSeesMyPosts')
                and not public.is_blocked(v_uid, p.user_id)
                and (p.hidden_at is null or p.user_id = v_uid or public.is_platform_admin())
                and (p.user_id = v_uid or not public.is_private_account(p.user_id)
                     or (p.business_id is not null
                         and exists (select 1 from public.businesses b where b.id = p.business_id and b.status = 'verified'))
                     or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = p.user_id))));
  elsif p_content_type = 'message' then
    select m.user_id, r.business_id,
           jsonb_build_object('body', m.body, 'media_url', m.media_url, 'type', m.type, 'metadata', m.metadata, 'room_id', m.room_id, 'created_at', m.created_at,
                              'card_text', case when m.type = 'tod_draw' then
                                 (select jsonb_object_agg(c.locale, c.body) from public.tod_cards c where c.concept_id = m.metadata->>'concept_id') end)
      into v_reported, v_business, v_snapshot
      from public.messages m join public.rooms r on r.id = m.room_id
     where m.id = p_content_id and public.can_access_room(m.room_id);
  elsif p_content_type = 'dm_message' then
    select d.sender_id,
           jsonb_build_object('body', d.body, 'media_url', d.media_url, 'voice_url', d.voice_url, 'conversation_id', d.conversation_id, 'created_at', d.created_at)
      into v_reported, v_snapshot
      from public.dm_messages d join public.dm_conversations c on c.id = d.conversation_id
     where d.id = p_content_id and (c.user_a = v_uid or c.user_b = v_uid);
  elsif p_content_type = 'story' then
    -- only a story the reporter could see: same visibility as the stories_read policy (not blocked, public or followed), alive, not hidden yet
    select s.user_id, jsonb_build_object('media_url', s.media_url, 'text_overlay', s.text_overlay, 'created_at', s.created_at)
      into v_reported, v_snapshot
      from public.stories s
     where s.id = p_content_id and s.expires_at > now() and s.hidden_at is null
       and (s.user_id = v_uid
            or (not public.is_blocked(v_uid, s.user_id)
                and (not public.is_private_account(s.user_id)
                     or exists (select 1 from public.follows f where f.follower_id = v_uid and f.following_id = s.user_id))));
  elsif p_content_type = 'review' then
    -- 293: only a review the reporter can see (visible, venue visible to them, no block either way with its author)
    select r.user_id, r.business_id,
           jsonb_build_object('body', r.body, 'rating', r.rating, 'business_id', r.business_id, 'response', r.response, 'created_at', r.created_at)
      into v_reported, v_business, v_snapshot
      from public.reviews r
     where r.id = p_content_id and r.status = 'visible' and public.business_visible_to(r.business_id) and not public.is_blocked(v_uid, r.user_id);
  end if;

  if v_snapshot is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  if v_reported = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;
  -- 301: cómo se veía a la persona reportada en el local. En un mensaje el local es seguro; en un reporte de persona se
  -- DEDUCE (los dos presentes ahora en el mismo local) y por eso no se toca reports.business_id.
  if p_content_type = 'message' then
    v_venue := v_business;
  elsif p_content_type = 'user' then
    select r.business_id into v_venue
      from public.room_geo_presence a
      join public.rooms r on r.id = a.room_id
     where a.user_id = v_uid and a.expires_at > now()
       and public.venue_is_present(r.business_id, v_reported)
     order by a.last_seen_at desc limit 1;
  end if;
  if v_venue is not null then
    v_snapshot := v_snapshot || jsonb_build_object('venue', (
      select jsonb_build_object('business_id', b.id, 'business_name', b.name, 'mode', n.mode,
                                'nickname', case when n.mode = 'nickname' then n.display_name end, 'inferred', p_content_type = 'user')
        from public.businesses b cross join lateral public.venue_shown(b.id, v_reported, null) n
       where b.id = v_venue));
  end if;


  perform pg_advisory_xact_lock(hashtextextended('reports:' || v_uid::text, 0));  -- 282: serialises dedupe + daily cap

  select id into v_existing from public.reports
   where reporter_id = v_uid and content_type = p_content_type
     and coalesce(content_id, reported_user_id) = p_content_id
     and created_at > now() - interval '24 hours'
   order by created_at desc limit 1;
  if v_existing is not null then return v_existing; end if;

  if (select count(*) from public.reports where reporter_id = v_uid and created_at > now() - interval '24 hours') >= 20 then
    raise exception 'report_limit' using errcode = '42501';
  end if;

  insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, status, business_id)
  values (v_uid, v_reported, p_content_type, case when p_content_type = 'user' then null else p_content_id end,
          p_reason, v_details, v_snapshot, 'pending', v_business)
  returning id into v_id;
  return v_id;
end;
$function$;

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
    select r.content_type, r.evidence, r.reported_user_id::text as uid, f.val, f.def
    from r
    cross join lateral (
      select r.snapshot ->> 'media_url' as val, null::text as def   -- def: bucket de una ruta suelta, si no lo decide el tipo de contenido
      union all select r.snapshot ->> 'voice_url', null
      union all select r.snapshot ->> 'avatar_url', null
      union all select r.snapshot ->> 'cover_url', 'covers'         -- 314
      union all select e, null from jsonb_array_elements_text(
        case when jsonb_typeof(r.snapshot -> 'media_urls') = 'array' then r.snapshot -> 'media_urls' else '[]'::jsonb end) e
    ) f
    where f.val is not null and f.val <> ''
  ), sized as (
    select refs.*, sum(length(split_part(split_part(refs.val, '?', 1), '#', 1))) over (order by length(split_part(split_part(refs.val, '?', 1), '#', 1)), refs.val rows unbounded preceding) as used
    from refs
  ), parsed as (
    select sized.content_type, sized.evidence, sized.uid, sized.val, sized.def,
           regexp_match(case when sized.used <= 1000000 then private.storage_url_text(sized.val) else sized.val end, 'storage/v1/(?:object|render/image)/(?:public|sign|authenticated)/([^/]+)/(.+)$', 'i') as m
    from sized
  ), resolved as (
    select p.content_type, p.evidence, p.uid,
           case when p.m is not null then p.m[1]
                when p.def is not null then p.def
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
    and (case x.b  -- el archivo es de la persona reportada (mismas formas de ruta que storage_user_object_paths)
          when 'dm-media' then split_part(x.pth, '/', 2) = x.uid
          when 'voice-notes' then split_part(x.pth, '/', 1) = 'room' and split_part(x.pth, '/', 3) = x.uid
          else split_part(x.pth, '/', 1) = x.uid
        end
        -- 312: lo que se publicó o se puso en el perfil se copia aunque sea de otra carpeta. Solo buckets PÚBLICOS: un archivo privado ajeno no se
        -- enseña a nadie nuevo. La copia va a report-evidence, privada.
        or (x.content_type in ('post', 'story', 'user') and x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media')))
    and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth);
$function$;
