-- 297 · E0 — la dirección legible de una mesa funciona con cualquier nombre.
--
-- {local}.jchat.cloud/{mesa}-{código}: la app instalada solo acepta 1–8 letras o dígitos en {mesa}, así que "Table 1" o "Terraza Norte"
-- no podían cumplir la comparación con la etiqueta. Desde aquí la mesa se identifica SOLO por su código dentro del local (único:
-- tables_short_code_key); {mesa} es decorativo. Lo demás es la definición vigente (262 + desempate de la 289): table_label real,
-- table_qr_token y business_visible_to. Los permisos se conservan.

CREATE OR REPLACE FUNCTION public.resolve_venue_entry(p_venue text DEFAULT NULL::text, p_label text DEFAULT NULL::text, p_code text DEFAULT NULL::text, p_token text DEFAULT NULL::text)
 RETURNS TABLE(business_id uuid, business_name text, business_slug text, logo_url text, room_id uuid, table_label text, table_qr_token text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_venue text := nullif(lower(btrim(p_venue)), '');
  v_biz   uuid;
  v_room  uuid;
  v_label text;
  v_ttok  text;
begin
  if nullif(btrim(p_token), '') is not null then
    select r.business_id, r.id into v_biz, v_room
    from public.rooms r
    join public.businesses b on b.id = r.business_id
    where r.qr_token = btrim(p_token) and r.is_active and b.is_active
      and (v_venue is null or b.subdomain = v_venue or b.slug = v_venue);
  elsif v_venue is not null then
    select b.id into v_biz
    from public.businesses b
    where b.is_active and (b.subdomain = v_venue or b.slug = v_venue)
    order by (b.subdomain = v_venue) desc nulls last, b.created_at asc, b.id asc
    limit 1;

    if v_biz is not null and nullif(btrim(p_label), '') is not null and nullif(btrim(p_code), '') is not null then
      select t.label, t.qr_token into v_label, v_ttok
      from public.tables t
      where t.business_id = v_biz and t.is_active
        and t.short_code = lower(btrim(p_code))
      limit 1;
      if v_label is null then
        return;
      end if;
    end if;
  end if;

  if v_biz is null then
    return;
  end if;
  if not public.business_visible_to(v_biz) then
    return;  -- local del grupo de prueba (262): para quien no es del grupo, es como si no existiera
  end if;

  if v_room is null then
    select r.id into v_room
    from public.rooms r
    where r.business_id = v_biz and r.is_active and r.parent_room_id is null
    order by r.is_main desc, r.sort asc nulls last, r.created_at asc
    limit 1;
  end if;

  if v_room is null then
    return;
  end if;

  return query
    select b.id, b.name, b.slug, b.logo_url, v_room, v_label, v_ttok
    from public.businesses b where b.id = v_biz;
end;
$function$;
