-- Rollback de la 313: repone may_delete_original como la 310 (md5 8232f0009fbca315fea02da71365c12c). Reabre el fallo del NULL. Repetible.
create or replace function private.may_delete_original(p_reported uuid, p_bucket text, p_path text) returns boolean
language sql stable security definer set search_path = ''
as $$
  select o.owner = p_reported::text
      or not exists (select 1 from public.users u where u.id::text = o.owner and u.id is distinct from p_reported)
    from (select split_part(p_path, '/', case p_bucket when 'dm-media' then 2 when 'voice-notes' then 3 else 1 end) as owner) o
$$;
revoke all on function private.may_delete_original(uuid, text, text) from public, anon, authenticated, service_role;
