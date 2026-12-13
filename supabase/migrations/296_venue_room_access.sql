-- 296 · E0 — los clientes pueden usar las salas y subchats del local en el que están.
--
-- El fallo: can_access_room exigía room_geo_presence EN ESA sala, y la presencia solo se escribe para la sala por la que se entra
-- (check_geofence_and_join_room), así que quien entraba por la principal no podía leer ni escribir en un subchat de mesa.
--
-- Regla nueva (solo cambia esta función; todo lo que la usa — políticas de messages y tod_rounds, notas de voz, reportes, lista de
-- presentes, Verdad o Reto — la hereda):
--   · vale la presencia vigente en cualquier sala activa del MISMO local (para una sala activa); la presencia directa en la sala sigue
--     valiendo como antes;
--   · sala con contraseña: además room_members vigente de esa sala (lo que escribe verify_room_password / el QR);
--   · veto de la sala, como antes; vetado de la sala PRINCIPAL = fuera de todo el local;
--   · el dueño, como antes.
-- El índice es pequeño (la tabla solo guarda presencias de 10 minutos): crearlo no bloquea de forma apreciable.

create index if not exists idx_room_geo_presence_user_expires on public.room_geo_presence (user_id, expires_at);

create or replace function public.can_access_room(_room_id uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1 from public.rooms r where r.id = _room_id and (
      exists (select 1 from public.businesses b where b.id = r.business_id and b.owner_id = auth.uid())
      or (
        not public.is_banned_from_room(_room_id, auth.uid())
        -- la sala principal es la misma que elige resolve_venue_entry
        and not public.is_banned_from_room(
          (select m.id from public.rooms m
            where m.business_id = r.business_id and m.is_active and m.parent_room_id is null
            order by m.is_main desc, m.sort asc nulls last, m.created_at asc
            limit 1),
          auth.uid())
        and (
          exists (
            select 1 from public.room_geo_presence g
            where g.room_id = _room_id and g.user_id = auth.uid() and g.expires_at > now()
          )
          or (r.is_active and exists (
            select 1 from public.room_geo_presence g
              join public.rooms pr on pr.id = g.room_id
             where g.user_id = auth.uid() and g.expires_at > now()
               and pr.business_id = r.business_id and pr.is_active
          ))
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
$function$;

revoke all on function public.can_access_room(uuid) from public, anon;
grant execute on function public.can_access_room(uuid) to authenticated, service_role;
