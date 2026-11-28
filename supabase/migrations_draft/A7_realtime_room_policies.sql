-- BORRADOR (NO es una migración; el CLI no lo lee): A7 / MOB-1 — políticas de Realtime Authorization para presence:<roomId> y room:<roomId>.
-- INERTE mientras ningún cliente use `private: true`: con «Allow public access» activo las políticas de realtime.messages solo se evalúan para canales privados.
-- No se aplica en el Lote H (apagar «Allow public access» exige canales privados en TODA la app y el dashboard, y forzar actualización; ver el informe).
-- Prueba local: bash supabase/scripts/test_279_local.sh (sección A7).

create or replace function public.realtime_room_allowed(p_topic text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_m    text[] := regexp_match(coalesce(p_topic, ''), '^(presence|room):([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$');
  v_room uuid;
begin
  if v_m is null or auth.uid() is null then return false; end if;
  v_room := v_m[2]::uuid;
  return public.can_access_room(v_room)
      or exists (select 1 from public.rooms r where r.id = v_room and public.is_employee_of_business(r.business_id));
end;
$$;
revoke all on function public.realtime_room_allowed(text) from public, anon;
grant execute on function public.realtime_room_allowed(text) to authenticated, service_role;

create policy "rt: room members read presence and room broadcast" on realtime.messages
  for select to authenticated
  using (extension in ('presence', 'broadcast') and public.realtime_room_allowed((select realtime.topic())));

create policy "rt: room members write presence and room broadcast" on realtime.messages
  for insert to authenticated
  with check (extension in ('presence', 'broadcast') and public.realtime_room_allowed((select realtime.topic())));
