-- Rollback de 284. DESTRUCTIVO: lo ejecuta Juan en el SQL Editor. Si la 285 está aplicada, primero su rollback (devuelve los permisos que la web antigua necesita).
-- Quita admin_grant_role / admin_revoke_role / admin_log_business_access, restaura owner_business_reports(uuid) (282) y admin_set_business_status (245).

drop function if exists public.admin_grant_role(uuid, text);
drop function if exists public.admin_revoke_role(uuid, text);
drop function if exists public.admin_log_business_access(uuid, text);
drop function if exists public.owner_business_reports(uuid, text);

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
revoke all on function public.owner_business_reports(uuid) from public, anon;
grant execute on function public.owner_business_reports(uuid) to authenticated, service_role;

create or replace function public.admin_set_business_status(p_business_id uuid, p_status text)
returns void
language plpgsql security definer set search_path to 'public'
as $$
begin
  if not public.is_platform_admin() then
    raise exception 'not authorized';
  end if;
  if p_status not in ('pending_verification','verified','rejected','active','suspended','closed') then
    raise exception 'invalid status: %', p_status;
  end if;

  if p_status = 'verified' then
    update public.businesses
      set status = p_status, verified_by = auth.uid(), verified_at = now()
      where id = p_business_id;
  else
    update public.businesses
      set status = p_status, verified_by = null, verified_at = null
      where id = p_business_id;
  end if;
end;
$$;
revoke all on function public.admin_set_business_status(uuid, text) from public;
grant execute on function public.admin_set_business_status(uuid, text) to authenticated, service_role;
