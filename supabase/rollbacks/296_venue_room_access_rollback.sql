-- Rollback de la 296: can_access_room como en 245_baseline.sql y sin el índice nuevo.
CREATE OR REPLACE FUNCTION "public"."can_access_room"("_room_id" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.rooms r where r.id = _room_id and (
      exists (select 1 from public.businesses b where b.id = r.business_id and b.owner_id = auth.uid())
      or (
        not public.is_banned_from_room(_room_id, auth.uid())
        and exists (
          select 1 from public.room_geo_presence g
          where g.room_id = _room_id and g.user_id = auth.uid() and g.expires_at > now()
        )
        and (
          r.is_password_protected = false
          or exists (
            select 1 from public.room_members m
            where m.room_id = _room_id and m.user_id = auth.uid() and m.expires_at > now()
          )
        )
      )
    )
  );
$$;

drop index if exists public.idx_room_geo_presence_user_expires;
