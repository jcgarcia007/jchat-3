-- Rollback de 285. DESTRUCTIVO en el sentido de seguridad (reabre permisos): lo ejecuta Juan en el SQL Editor. Solo si la web antigua sigue en producción.

do $$
begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'reports' and policyname = 'reports_read_owner') then
    create policy "reports_read_owner" on public.reports for select to authenticated
      using (business_id is not null and exists (select 1 from public.businesses b where b.id = reports.business_id and b.owner_id = auth.uid()));
  end if;
end $$;

grant insert, delete on public.admin_roles to authenticated;
grant select, references, trigger, truncate, maintain on public.admin_roles to anon;
