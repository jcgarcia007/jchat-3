-- 284 · Seguridad L3-3 (parte ADITIVA: se aplica ANTES de subir la web nueva; la restrictiva es la 285)
-- ESTADO: APLICADA en producción el 2026-12-06 (Planning, MCP).
--   A. owner_business_reports: el panel del dueño (Match y Verdad o reto) deja de leer `reports` y usa esta función, sin reporter_id,
--      sin texto libre del denunciante, sin snapshot completo, sin evidencia ni notas de la plataforma (P03A-02).
--   B. admin_grant_role / admin_revoke_role: único camino para dar y quitar roles de administración, con registro en security_logs (P05C-01).
--   C. admin_log_business_access (acceso silencioso con registro del servidor) y admin_set_business_status con registro y sin borrar
--      verified_by / verified_at al salir de «verified» (P05C-03, solo esos dos puntos).
-- Nada de esto quita permisos: con la 284 la web ANTIGUA sigue funcionando igual (lee reports y escribe admin_roles / security_logs como hoy).
-- Todo es idempotente salvo el cambio de tipo de retorno de owner_business_reports (drop + create en esta misma transacción; nadie lo usa hoy).

-- ═════════════════════════════════════ A · owner_business_reports (P03A-02) ═════════════════════════════════════
-- De dónde sale cada columna:
--   id, content_type, status, priority, created_at, reported_user_id, content_id ........ reports (datos del reporte, no del denunciante)
--   reason_code ............ reports.reason: solo el CÓDIGO (lo que hay antes de «:»), de una lista cerrada; el texto libre no sale
--   room_id, message_type, message_body ....... messages del mismo negocio (contenido del denunciado, ya visible para el dueño en su sala)
--   tod_kind, tod_category, tod_card_text ..... reports.snapshot: SOLO el tipo (tod_round / tod_draw), la categoría de la ronda y el texto de la
--                                               carta por idioma; el snapshot es contenido del denunciado, nunca datos del denunciante
-- NO sale: reporter_id, details, admin_note, resolution, resolved_by, evidence, snapshot completo.
-- p_kind: 'match' (reportes de Match), 'tod' (rondas y cartas de Verdad o reto) o null (todo). Filtra DENTRO para que un tipo no desplace al otro
-- del límite de 200 filas. Un valor desconocido no devuelve nada.
drop function if exists public.owner_business_reports(uuid);
create or replace function public.owner_business_reports(p_business uuid, p_kind text default null)
returns table (id uuid, content_type text, reason_code text, status text, priority text, created_at timestamptz,
               reported_user_id uuid, content_id uuid, room_id uuid, message_type text, message_body text,
               tod_kind text, tod_category text, tod_card_text jsonb)
language sql stable security definer set search_path = ''
as $$
  select p.id, p.content_type,
         case when split_part(p.reason, ':', 1) in ('spam','harassment','hate','threat_violence','sexual_content','child_safety',
                                                    'impersonation','copyright','explicit','minor','scam','other')
              then split_part(p.reason, ':', 1) else 'other' end,
         p.status, p.priority, p.created_at, p.reported_user_id, p.content_id, m.room_id, m.type, m.body,
         case when p.content_type = 'message' and p.snapshot->>'type' in ('tod_round', 'tod_draw') then p.snapshot->>'type' end,
         case when p.content_type = 'message' and p.snapshot->>'type' in ('tod_round', 'tod_draw') then p.snapshot->'metadata'->>'category' end,
         case when p.content_type = 'message' and p.snapshot->>'type' in ('tod_round', 'tod_draw')
               and jsonb_typeof(p.snapshot->'card_text') = 'object' then p.snapshot->'card_text' end
    from public.reports p
    join public.businesses b on b.id = p.business_id and b.owner_id = (select auth.uid())
    left join lateral (
      select x.room_id, x.type, x.body
        from public.messages x join public.rooms r on r.id = x.room_id and r.business_id = p.business_id
       where p.content_type = 'message' and x.id = p.content_id
    ) m on true
   where p.business_id = p_business
     and (p_kind is null
          or (p_kind = 'match' and p.content_type = 'match')
          or (p_kind = 'tod' and p.content_type = 'message' and p.snapshot->>'type' in ('tod_round', 'tod_draw')))
   order by p.created_at desc
   limit 200
$$;
comment on function public.owner_business_reports(uuid, text) is
  'Venue owner''s view of its reports (match | tod | all). No reporter, free text, full snapshot, evidence or platform notes. Authenticated only.';
revoke all on function public.owner_business_reports(uuid, text) from public, anon;
grant execute on function public.owner_business_reports(uuid, text) to authenticated, service_role;

-- ═════════════════════════════════════ B · roles de administración (P05C-01) ═════════════════════════════════════
-- Quién puede: solo quien tiene una fila `super_admin` en admin_roles (is_platform_admin() acepta cualquier fila, y users.role = 'super_admin'
-- también; eso basta para ver el panel pero NO para repartir poder). Lista cerrada de roles = los seis que ofrece la pantalla Equipo.
-- En la base de datos NADA distingue hoy a ops/compliance/finance/security/communications entre sí: is_platform_admin() acepta cualquiera y solo
-- `super_admin` cambia algo (estas funciones). No se inventa ningún permiso nuevo.
create or replace function public.admin_grant_role(p_user uuid, p_role text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := (select auth.uid()); v_id uuid; v_new boolean := false;
begin
  if v_uid is null or not exists (select 1 from public.admin_roles r where r.user_id = v_uid and r.role = 'super_admin') then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_role is null or p_role not in ('super_admin', 'ops_admin', 'compliance_admin', 'finance_admin', 'security_admin', 'communications_admin') then
    raise exception 'invalid_role' using errcode = '22023';
  end if;
  if p_user is null or not exists (select 1 from public.users u where u.id = p_user) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('admin_roles', 0));

  insert into public.admin_roles (user_id, role, permissions) values (p_user, p_role, '{}')
  on conflict (user_id, role) do nothing
  returning id into v_id;
  v_new := v_id is not null;
  if not v_new then
    select r.id into v_id from public.admin_roles r where r.user_id = p_user and r.role = p_role;
  else
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (v_uid, 'admin_role_granted', 'user', p_user, p_role);
  end if;
  return v_id;
end;
$$;

create or replace function public.admin_revoke_role(p_user uuid, p_role text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null or not exists (select 1 from public.admin_roles r where r.user_id = v_uid and r.role = 'super_admin') then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_user is null or p_role is null then raise exception 'invalid_target' using errcode = '22023'; end if;
  if p_user = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('admin_roles', 0));

  if not exists (select 1 from public.admin_roles r where r.user_id = p_user and r.role = p_role) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if p_role = 'super_admin'
     and not exists (select 1 from public.admin_roles r where r.role = 'super_admin' and r.user_id <> p_user) then
    raise exception 'last_super_admin' using errcode = '22023';
  end if;

  delete from public.admin_roles r where r.user_id = p_user and r.role = p_role;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (v_uid, 'admin_role_revoked', 'user', p_user, p_role);
end;
$$;

revoke all on function public.admin_grant_role(uuid, text), public.admin_revoke_role(uuid, text) from public, anon;
grant execute on function public.admin_grant_role(uuid, text), public.admin_revoke_role(uuid, text) to authenticated;

-- ═════════════════════════════════════ C · registro de accesos y estados (P05C-03, 2 puntos) ═════════════════════════════════════
-- C1. «Acceso silencioso»: antes la web insertaba en security_logs desde el navegador (sin política de INSERT: fallaba sin que nadie lo viera y
-- aun así mostraba «registrado»). Ahora lo escribe el servidor; si falla, la web NO concede el acceso.
create or replace function public.admin_log_business_access(p_business uuid, p_reason text default null)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := (select auth.uid()); v_id uuid;
begin
  if v_uid is null or not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_business is null or not exists (select 1 from public.businesses b where b.id = p_business) then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (v_uid, 'super_admin_silent_access', 'business', p_business,
          coalesce(nullif(left(trim(coalesce(p_reason, '')), 500), ''), 'Silent access by Super Admin.'))
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.admin_log_business_access(uuid, text) from public, anon;
grant execute on function public.admin_log_business_access(uuid, text) to authenticated;

-- C2. admin_set_business_status: misma firma, mismos errores y mismos estados; añade el registro (actor, negocio, estado anterior y nuevo)
-- y deja de borrar verified_by / verified_at al salir de «verified» (la pantalla de verificación solo los muestra con status = 'verified').
-- Un negocio que no existe sigue sin hacer nada (como antes) y no se registra.
create or replace function public.admin_set_business_status(p_business_id uuid, p_status text)
returns void
language plpgsql security definer set search_path to 'public'
as $$
declare v_prev text;
begin
  if not public.is_platform_admin() then
    raise exception 'not authorized';
  end if;
  if p_status not in ('pending_verification','verified','rejected','active','suspended','closed') then
    raise exception 'invalid status: %', p_status;
  end if;

  select b.status into v_prev from public.businesses b where b.id = p_business_id for update;
  if not found then return; end if;

  if p_status = 'verified' then
    update public.businesses
      set status = p_status, verified_by = auth.uid(), verified_at = now()
      where id = p_business_id;
  else
    update public.businesses
      set status = p_status
      where id = p_business_id;
  end if;

  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (auth.uid(), 'business_status_changed', 'business', p_business_id, coalesce(v_prev, '?') || ' -> ' || p_status);
end;
$$;
revoke all on function public.admin_set_business_status(uuid, text) from public;
grant execute on function public.admin_set_business_status(uuid, text) to authenticated, service_role;
