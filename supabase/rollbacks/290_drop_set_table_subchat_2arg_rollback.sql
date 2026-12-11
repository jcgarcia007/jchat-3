-- Rollback de 290: vuelve a crear public.set_table_subchat(uuid, boolean) EXACTAMENTE como está en 245_baseline.sql (~6474–6515 y permisos 14470–14472).
-- AVISO: volver atrás REINTRODUCE el fallo: con las dos versiones, PostgREST no resuelve la llamada con dos argumentos con nombre (PGRST203)
-- y el subchat por mesa del panel deja de funcionar. Úsalo solo si 290 causara otro problema peor.

CREATE OR REPLACE FUNCTION "public"."set_table_subchat"("p_table_id" "uuid", "p_enable" boolean) RETURNS "uuid"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_biz   uuid;
  v_room  uuid;
  v_main  uuid;
  v_label text;
begin
  select business_id, room_id, label into v_biz, v_room, v_label
  from public.tables where id = p_table_id;
  if v_biz is null then raise exception 'TABLE_NOT_FOUND'; end if;

  if not (public.owns_business_of_table(p_table_id) or public.is_platform_admin()) then
    raise exception 'NOT_ALLOWED';
  end if;

  if p_enable then
    if v_room is not null then return v_room; end if;
    select id into v_main from public.rooms
    where business_id = v_biz and is_main = true and is_active = true
    limit 1;
    if v_main is null then raise exception 'NO_MAIN_ROOM'; end if;

    insert into public.rooms (business_id, name, parent_room_id, is_main, is_active)
    values (v_biz, 'Mesa ' || v_label, v_main, false, true)
    returning id into v_room;

    update public.tables set room_id = v_room where id = p_table_id;
    return v_room;
  else
    if v_room is not null then
      update public.rooms set is_active = false where id = v_room;
      update public.tables set room_id = null where id = p_table_id;
    end if;
    return null;
  end if;
end $$;


ALTER FUNCTION "public"."set_table_subchat"("p_table_id" "uuid", "p_enable" boolean) OWNER TO "postgres";

REVOKE ALL ON FUNCTION "public"."set_table_subchat"("p_table_id" "uuid", "p_enable" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."set_table_subchat"("p_table_id" "uuid", "p_enable" boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_table_subchat"("p_table_id" "uuid", "p_enable" boolean) TO "service_role";
