-- Rollback de 282. DESTRUCTIVO: lo ejecuta Juan en el SQL Editor. Restaura match_report (245), report_content (250) y el saneado (279).

drop function if exists public.room_present_users(uuid);
drop function if exists public.owner_business_reports(uuid);

CREATE OR REPLACE FUNCTION "public"."match_report"("p_business_id" "uuid", "p_reported_user_id" "uuid", "p_reason" "text", "p_details" "text" DEFAULT NULL::"text") RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare v_uid uuid := auth.uid(); v_id uuid; v_owner uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_reason not in ('harassment','explicit','minor','scam','other') then raise exception 'invalid_reason' using errcode = '22023'; end if;
  if p_reported_user_id = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;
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

create or replace function public.reports_client_sanitize()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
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
  end if;
  return new;
end;
$$;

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
    select u.id, jsonb_build_object('display_name', u.display_name, 'username', u.username, 'avatar_url', u.avatar_url)
      into v_reported, v_snapshot from public.users u where u.id = p_content_id;
  elsif p_content_type = 'post' then
    select p.user_id, p.business_id, jsonb_build_object('caption', p.caption, 'media_urls', p.media_urls, 'created_at', p.created_at)
      into v_reported, v_business, v_snapshot from public.posts p where p.id = p_content_id;
  elsif p_content_type = 'comment' then
    select c.user_id, jsonb_build_object('body', c.body, 'post_id', c.post_id, 'created_at', c.created_at)
      into v_reported, v_snapshot from public.comments c where c.id = p_content_id;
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
