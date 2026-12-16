-- E6m · 313: un reporte sin persona reportada (su cuenta se eliminó: FK ON DELETE SET NULL) no puede borrar el archivo de una cuenta viva.
-- La función de la 310 devolvía NULL en ese caso y el `if not … then return false` de evidence_copy_done no cortaba. El arreglo va en la función,
-- que ahora nunca devuelve NULL, para que valga en cualquier forma de llamarla. No destructiva y repetible.
-- OJO: volver a ejecutar la 310 repone la versión anterior; después hay que volver a ejecutar esta.
set local lock_timeout = '5s';

create or replace function private.may_delete_original(p_reported uuid, p_bucket text, p_path text) returns boolean
language sql stable security definer set search_path = ''
as $$
  -- coalesce: cualquier duda (NULL) es «no borrar»
  select coalesce(
           o.owner = p_reported::text
           or not exists (select 1 from public.users u where u.id::text = o.owner and u.id is distinct from p_reported),
           false)
    from (select split_part(p_path, '/', case p_bucket when 'dm-media' then 2 when 'voice-notes' then 3 else 1 end) as owner) o
$$;
revoke all on function private.may_delete_original(uuid, text, text) from public, anon, authenticated, service_role;
