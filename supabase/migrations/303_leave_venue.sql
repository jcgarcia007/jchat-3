-- 303 · «Salir del local» te quita al momento: presencia en todas las salas del local, sala que estabas mirando y mesa.
-- Necesita la 301. No destructiva de esquema e idempotente. Rollback: supabase/rollbacks/303_leave_venue_rollback.sql
--
-- Solo filas de quien llama (auth.uid()). No toca venue_identities (al volver conserva su apodo), room_members, mensajes,
-- DMs ni venue_exits: eso sigue siendo de venue_session_end (salida por radio o expulsión), que no cambia.
-- La app anterior no la llama; la app nueva sin esta función sale como hoy (la presencia caduca sola).
create or replace function public.leave_venue(p_business uuid)
 returns void language plpgsql security definer set search_path to '' as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'auth_required'; end if;
  delete from public.room_geo_presence g using public.rooms r
   where r.id = g.room_id and r.business_id = p_business and g.user_id = v_uid;
  delete from public.venue_room_views where user_id = v_uid and business_id = p_business;
  delete from public.venue_table_seats where user_id = v_uid and business_id = p_business;
  update public.match_presence set expires_at = now()
   where user_id = v_uid and business_id = p_business and expires_at > now();
end
$function$;
revoke all on function public.leave_venue(uuid) from public, anon;
grant execute on function public.leave_venue(uuid) to authenticated;
