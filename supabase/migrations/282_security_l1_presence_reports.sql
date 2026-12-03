-- 282 — Seguridad L1-3: lista de presentes solo dentro del chat, reportes de Match sin abuso y privacidad del denunciante.
-- ESTADO: NO APLICADA. La aplica Planning por MCP cuando Juan diga «aplica 282».
--
-- Aditiva: no quita políticas ni permisos; la app (builds 18/19) y la web publicadas llaman igual y reciben la misma forma.
--   A. room_present_users(room): nueva (la usará el build 20). MOB-1 sigue abierto hasta que los canales Realtime cambien.
--   B. match_report: relación real con la persona, 20 reportes/día en total, un reporte abierto por pareja y motivo (P03D-02).
--   C. business_id fijado por el servidor; report_content solo sobre contenido visible; owner_business_reports (P03A-02, DB-10).
--      La política reports_read_owner NO se quita aquí.
-- Rollback: supabase/rollbacks/282_security_l1_presence_reports_rollback.sql

-- A. Who is in a room, only for someone who can be in that room right now.
create or replace function public.room_present_users(p_room uuid)
returns table (id uuid, username text, display_name text, avatar_url text)
language sql stable security definer set search_path = ''
as $$
  select u.id, u.username, u.display_name, u.avatar_url
    from public.room_geo_presence g
    join public.rooms r on r.id = g.room_id
    join public.users u on u.id = g.user_id
   where g.room_id = p_room
     and (select auth.uid()) is not null
     and public.can_access_room(p_room)
     and g.expires_at > now()
     and not public.is_blocked((select auth.uid()), g.user_id)
     and not public.is_banned_from_room(p_room, g.user_id)
     and (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
     and (public.review_is_group_business(r.business_id) or not public.review_is_member(g.user_id))
   order by (g.user_id = (select auth.uid())) desc, g.last_seen_at desc, g.user_id
   limit 200
$$;
comment on function public.room_present_users(uuid) is
  'Present people of one room (room_geo_presence not expired). Empty for anyone who cannot access the room right now (can_access_room).';

-- C. The venue owner's view of its reports, without reporter, free text, snapshot, evidence or the platform's notes.
create or replace function public.owner_business_reports(p_business uuid)
returns table (id uuid, content_type text, reason_code text, status text, priority text, created_at timestamptz,
               reported_user_id uuid, content_id uuid, room_id uuid, message_type text, message_body text)
language sql stable security definer set search_path = ''
as $$
  select p.id, p.content_type,
         case when split_part(p.reason, ':', 1) in ('spam','harassment','hate','threat_violence','sexual_content','child_safety',
                                                    'impersonation','copyright','explicit','minor','scam','other')
              then split_part(p.reason, ':', 1) else 'other' end,
         p.status, p.priority, p.created_at, p.reported_user_id, p.content_id, m.room_id, m.type, m.body
    from public.reports p
    join public.businesses b on b.id = p.business_id and b.owner_id = (select auth.uid())
    left join lateral (
      select x.room_id, x.type, x.body
        from public.messages x join public.rooms r on r.id = x.room_id and r.business_id = p.business_id
       where p.content_type = 'message' and x.id = p.content_id
    ) m on true
   where p.business_id = p_business
   order by p.created_at desc
   limit 200
$$;

-- B.
create or replace function public.match_report(p_business_id uuid, p_reported_user_id uuid, p_reason text, p_details text default null)
returns uuid
language plpgsql security definer set search_path to 'public'
as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_owner uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_reason is null or p_reason not in ('harassment','explicit','minor','scam','other') then raise exception 'invalid_reason' using errcode = '22023'; end if;
  if p_reported_user_id is null or p_reported_user_id = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('reports:' || v_uid::text, 0));

  -- One open report per reporter -> reported and reason; 'minor' (urgent) also at most once per 24 h, whatever its status.
  -- A repeat answers with the existing id: no new row, no alert, no notification.
  select r.id into v_id from public.reports r
   where r.reporter_id = v_uid and r.reported_user_id = p_reported_user_id and r.content_type = 'match'
     and split_part(r.reason, ':', 1) = p_reason
     and (r.status = 'pending' or (p_reason = 'minor' and r.created_at > now() - interval '24 hours'))
   order by r.created_at desc limit 1;
  if v_id is not null then return v_id; end if;

  -- A real Match relation at THIS venue (what match_get_profile / match_get_activity let the person see), or an ephemeral Match chat,
  -- or both having been in this venue's Match in the last 24 h (so a report right after leaving is not lost).
  if not (
       public.match_common_business(v_uid, p_reported_user_id) is not distinct from p_business_id and p_business_id is not null
    or exists (select 1 from public.matches m where m.business_id = p_business_id
                and m.user_a = least(v_uid, p_reported_user_id) and m.user_b = greatest(v_uid, p_reported_user_id))
    or exists (select 1 from public.match_swipes s where s.business_id = p_business_id
                and ((s.swiper_id = v_uid and s.target_id = p_reported_user_id)
                  or (s.swiper_id = p_reported_user_id and s.target_id = v_uid and s.action in ('like','super') and s.undone_at is null)))
    or exists (select 1 from public.dm_conversations c where c.ephemeral_business_id = p_business_id
                and c.user_a = least(v_uid, p_reported_user_id) and c.user_b = greatest(v_uid, p_reported_user_id))
    or exists (select 1 from public.match_presence v
                 join public.match_presence t on t.business_id = v.business_id and t.user_id = p_reported_user_id
                where v.user_id = v_uid and v.business_id = p_business_id
                  and v.active_since is not null and v.last_seen_at > now() - interval '24 hours'
                  and t.active_since is not null and t.last_seen_at > now() - interval '24 hours')
  ) then
    raise exception 'invalid_target' using errcode = '22023';
  end if;

  if (select count(*) from public.reports r where r.reporter_id = v_uid and r.created_at > now() - interval '24 hours') >= 20 then
    raise exception 'report_limit' using errcode = '42501';
  end if;

  insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, status, business_id)
  values (v_uid, p_reported_user_id, 'match', null, p_reason || coalesce(': ' || left(p_details, 500), ''), 'pending', p_business_id)
  returning id into v_id;
  -- doble destino: cola del superadmin (ya lee reports) + aviso al dueño del local
  select owner_id into v_owner from public.businesses where id = p_business_id;
  if v_owner is not null and v_owner <> v_uid then
    insert into public.notifications (user_id, type, payload)
    values (v_owner, 'work_alert', jsonb_build_object('kind','match_report','business_id', p_business_id, 'report_id', v_id, 'reason', p_reason, 'reported_user_id', p_reported_user_id));
  end if;
  return v_id;
end;
$$;

-- C. Saneado de INSERT directos (279 + 282).
create or replace function public.reports_client_sanitize()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    -- 282: the venue of a report is derived by the server from the reported content (what the client sends is ignored). The two
    -- lookups run with the client's own RLS: content the reporter cannot see gives no venue.
    new.business_id := case new.content_type
      when 'message' then (select r.business_id from public.messages m join public.rooms r on r.id = m.room_id where m.id = new.content_id)
      when 'post' then (select p.business_id from public.posts p where p.id = new.content_id)
    end;
  end if;
  if current_user in ('authenticated', 'anon') and not public.is_platform_admin() then
    new.status := 'pending';
    new.priority := 'normal';            -- trg_reports_priority la sube sola (child_safety / minor → urgent; threat_violence → high)
    new.resolution := null;
    new.resolved_at := null;
    new.resolved_by := null;
    new.admin_note := null;
    new.evidence := '[]'::jsonb;
    new.evidence_copied_at := null;
    new.snapshot := null;                -- lo arma el servidor en report_content; un INSERT directo no lo necesita
    if (select count(*) from public.reports r where r.reporter_id = new.reporter_id and r.created_at > now() - interval '24 hours') >= 20 then
      raise exception 'report_limit' using errcode = '42501';
    end if;
    -- 282: a direct INSERT cannot raise a second urgent alert about the same person on the same day
    if lower(split_part(coalesce(new.reason, ''), ':', 1)) in ('child_safety', 'minor')
       and exists (select 1 from public.reports r where r.reporter_id = new.reporter_id and r.priority = 'urgent'
                    and r.reported_user_id is not distinct from new.reported_user_id and r.created_at > now() - interval '24 hours') then
      raise exception 'report_limit' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

-- C. report_content (250 + 282).
CREATE OR REPLACE FUNCTION "public"."report_content"("p_content_type" "text", "p_content_id" "uuid", "p_reason" "text", "p_details" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare
  v_uid uuid := auth.uid();
  v_reported uuid;
  v_business uuid;
  v_snapshot jsonb;
  v_existing uuid;
  v_id uuid;
  v_details text := nullif(left(trim(coalesce(p_details, '')), 1000), '');
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_content_type not in ('user','post','comment','message','dm_message','story') then
    raise exception 'invalid_content_type' using errcode = '22023';
  end if;
  if p_reason not in ('spam','harassment','hate','threat_violence','sexual_content','child_safety','impersonation','copyright','other') then
    raise exception 'invalid_reason' using errcode = '22023';
  end if;
  if p_reason = 'other' and v_details is null then raise exception 'details_required' using errcode = '22023'; end if;
  if p_content_id is null then raise exception 'not_found' using errcode = 'P0002'; end if;

  if p_content_type = 'user' then
    -- 282: the profile itself is public (view public_profiles); someone who blocked the reporter is out, unless they share a DM.
    select u.id, jsonb_build_object('display_name', u.display_name, 'username', u.username, 'avatar_url', u.avatar_url)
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
  end if;

  if v_snapshot is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  if v_reported = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;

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
$$;

revoke all on function public.room_present_users(uuid), public.owner_business_reports(uuid) from public, anon;
grant execute on function public.room_present_users(uuid), public.owner_business_reports(uuid) to authenticated, service_role;
