-- Vuelta atrás de la 301: las cinco funciones como estaban (298/300) y sin las funciones nuevas ni el disparador.
-- La tabla venue_identities y sus filas SE CONSERVAN (no destructivo); sin las funciones nadie la lee ni la escribe.
-- Aplicar antes la app sin el nombre por local no es necesario: la app trata la falta de estas funciones como «sin función».

CREATE OR REPLACE FUNCTION public.room_present_people(p_room uuid)
 RETURNS TABLE(id uuid, username text, display_name text, avatar_url text, table_label text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select u.id,
         case when p.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.username end,
         case when p.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.display_name end,
         u.avatar_url,
         case when (p.me or public.table_is_visible(u.id)) and not public.is_venue_staff(p.business_id, u.id) then
           (select t.label
              from public.venue_table_seats s
              join public.tables t on t.id = s.table_id and t.is_active
             where s.user_id = u.id and s.business_id = p.business_id and s.expires_at > now())
         end
    from (
      select g.user_id, r.business_id, max(g.last_seen_at) as last_seen_at, (g.user_id = (select auth.uid())) as me
        from public.rooms r
        join public.rooms gr on gr.business_id = r.business_id
        join public.room_geo_presence g on g.room_id = gr.id
       where r.id = p_room
         and (select auth.uid()) is not null
         and public.can_access_room(p_room)
         and g.expires_at > now()
         and not public.is_blocked((select auth.uid()), g.user_id)
         and not exists (
               select 1 from public.bans x
                where x.user_id = g.user_id
                  and (x.business_id = r.business_id
                       or x.room_id in (select r2.id from public.rooms r2 where r2.business_id = r.business_id)))
         and (public.review_is_group_business(r.business_id) or not public.review_is_member(g.user_id))
       group by g.user_id, r.business_id
    ) p
    join public.users u on u.id = p.user_id
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
   order by p.me desc, p.last_seen_at desc, u.id
   limit 200
$function$;

CREATE OR REPLACE FUNCTION public.room_people_tables(p_room uuid)
 RETURNS TABLE(id uuid, username text, display_name text, avatar_url text, table_label text, relation text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with ctx as (
    select r.id as room_id, r.business_id, (select auth.uid()) as me,
           exists (select 1 from public.tables t where t.room_id = r.id and t.business_id = r.business_id and t.is_active) as is_table
      from public.rooms r
     where r.id = p_room
       and (select auth.uid()) is not null
       and public.can_access_room(p_room)
  ),
  candidates as (
    -- presentes en el local (como room_present_people)
    select g.user_id, g.last_seen_at
      from ctx
      join public.rooms gr on gr.business_id = ctx.business_id
      join public.room_geo_presence g on g.room_id = gr.id
     where g.expires_at > now()
    union all
    -- en el subchat de una mesa: el dueño y el personal que lo tienen abierto (el dueño no tiene presencia)
    select v.user_id, v.seen_at
      from ctx
      join public.venue_room_views v on v.room_id = ctx.room_id and v.seen_at > now() - interval '2 minutes'
     where ctx.is_table and public.is_venue_staff(ctx.business_id, v.user_id)
    union all
    -- y quien pregunta, que se ve siempre a sí mismo
    select ctx.me, now() from ctx where ctx.is_table
  ),
  people as (
    select c.user_id, max(c.last_seen_at) as last_seen_at, ctx.business_id, ctx.room_id, ctx.is_table, (c.user_id = ctx.me) as me
      from candidates c, ctx
     where not public.is_blocked(ctx.me, c.user_id)
       and not exists (
             select 1 from public.bans x
              where x.user_id = c.user_id
                and (x.business_id = ctx.business_id
                     or x.room_id in (select r2.id from public.rooms r2 where r2.business_id = ctx.business_id)))
       and (public.review_is_group_business(ctx.business_id) or not public.review_is_member(c.user_id))
     group by c.user_id, ctx.business_id, ctx.room_id, ctx.is_table, ctx.me
  ),
  flagged as (
    select p.*,
           p.is_table
             and not public.is_venue_staff(p.business_id, p.user_id)
             and public.table_is_visible(p.user_id)
             and exists (select 1 from public.venue_table_seats s
                           join public.tables t on t.id = s.table_id and t.is_active
                          where s.user_id = p.user_id and s.business_id = p.business_id and s.expires_at > now()
                            and t.room_id = p.room_id) as anchored,
           exists (select 1 from public.venue_room_views v
                    where v.user_id = p.user_id and v.room_id = p.room_id and v.seen_at > now() - interval '2 minutes') as viewing
      from people p
  )
  select u.id,
         case when f.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.username end,
         case when f.me or coalesce(u.privacy_settings->>'showNameInVenueGallery', 'true') <> 'false' then u.display_name end,
         u.avatar_url,
         case when (f.me or public.table_is_visible(u.id)) and not public.is_venue_staff(f.business_id, u.id) then
           (select t.label
              from public.venue_table_seats s
              join public.tables t on t.id = s.table_id and t.is_active
             where s.user_id = u.id and s.business_id = f.business_id and s.expires_at > now())
         end,
         case when not f.is_table then 'present' when f.anchored then 'anchored' else 'visiting' end
    from flagged f
    join public.users u on u.id = f.user_id
   where (u.suspended_until is null or u.suspended_until <= now())
     and (not u.is_incognito or u.id = (select auth.uid()))
     and (not f.is_table or f.anchored or f.viewing or f.me)
   order by f.me desc, f.anchored desc, f.last_seen_at desc, u.id
   limit 200
$function$;

CREATE OR REPLACE FUNCTION public.match_card(p_viewer uuid, p_user uuid, p_business_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', u.id, 'username', u.username, 'display_name', u.display_name, 'avatar_url', u.avatar_url, 'bio', u.bio, 'is_verified', u.is_verified,
    'photos', coalesce((select jsonb_agg(p.path order by p.sort, p.created_at) from public.match_photos p where p.user_id = u.id and p.status = 'approved'), '[]'::jsonb),
    'interests', coalesce((select jsonb_agg(ui.interest_key order by ui.interest_key) from public.user_interests ui where ui.user_id = u.id), '[]'::jsonb),
    'common_interests', (select count(*) from public.user_interests a join public.user_interests b on b.interest_key = a.interest_key and b.user_id = p_user where a.user_id = p_viewer),
    'super_liked_me', exists (select 1 from public.match_swipes s where s.business_id = p_business_id and s.swiper_id = p_user and s.target_id = p_viewer and s.action = 'super' and s.undone_at is null)
  )
  from public.users u where u.id = p_user;
$function$;

CREATE OR REPLACE FUNCTION public.gift_offer_view(p_offer_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g public.gift_offers%rowtype; v_from jsonb; v_to jsonb; v_is_sender boolean;
begin
  select * into g from public.gift_offers where id = p_offer_id;
  if g.id is null or (g.from_user_id <> auth.uid() and g.to_user_id <> auth.uid()) then raise exception 'not_found' using errcode = '42501'; end if;
  v_is_sender := g.from_user_id = auth.uid();
  select jsonb_build_object('id', u.id, 'name', coalesce(u.display_name, '@'||u.username), 'avatar_url', u.avatar_url) into v_from from public.users u where u.id = g.from_user_id;
  select jsonb_build_object('id', u.id, 'name', coalesce(u.display_name, '@'||u.username), 'avatar_url', u.avatar_url) into v_to from public.users u where u.id = g.to_user_id;
  return jsonb_build_object('id', g.id, 'business_id', g.business_id, 'status', g.status, 'is_sender', v_is_sender, 'from', v_from, 'to', v_to,
    'items', (select jsonb_agg(i - 'price_cents') from jsonb_array_elements(g.items) i), 'item_count', (select sum((i->>'qty')::int) from jsonb_array_elements(g.items) i),
    'note', g.note, 'expires_at', g.expires_at, 'table_label', case when v_is_sender then null else g.table_label end,
    'total_cents', case when v_is_sender then g.total_cents else null end, 'order_id', g.order_id);
end;
$function$;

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

drop trigger if exists trg_venue_identity_on_entry on public.room_geo_presence;
drop function if exists public.venue_identity_on_entry();
drop function if exists public.set_venue_identity(uuid, text, text);
drop function if exists public.my_venue_identity(uuid);
drop function if exists public.venue_names(uuid, uuid[]);
drop function if exists public.venue_staff_names(uuid, uuid[]);
drop function if exists public.venue_push_name(uuid, uuid);
drop function if exists public.venue_shown(uuid, uuid, uuid);
drop function if exists public.venue_is_present(uuid, uuid);
drop function if exists public.venue_nick_key(text);
