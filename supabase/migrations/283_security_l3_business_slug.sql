-- 283 — Seguridad L3-2: formato y nombres reservados de businesses.slug (P04-06).
-- ESTADO: PENDIENTE de aplicar en producción (la aplica Planning por MCP cuando Juan diga «aplica 283»).
--
-- El host del chat de un local es https://<subdomain || slug>.jchat.cloud (web: lib/venueHost.ts). Hasta hoy nada impedía un slug como
-- `evil.com#`, y el dueño puede editarlo (UPDATE(slug) está concedido a authenticated). Esta migración pone la regla en la base:
--   A. Lista de nombres reservados en UN sitio: public.reserved_business_labels(). validate_business_subdomain() la lee (mismo comportamiento).
--   B. Trigger validate_business_slug(): un slug nuevo o cambiado no puede ser un nombre reservado. Las filas existentes no se tocan.
--   C. CHECK businesses_slug_format: ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ (una etiqueta DNS en minúsculas, 1-63). NOT VALID y luego VALIDATE;
--      si ya hay una fila mala, VALIDATE no corre y se lanza un error con el número de filas y ejemplos. Como la migración va en UNA
--      transacción, ese error la deshace entera (no queda nada a medias) y se puede repetir tras corregir las filas.
-- businesses.slug es NOT NULL desde el baseline (245) y UNIQUE: el CHECK no necesita contemplar NULL.
-- Aditiva y sin tocar datos. Rollback: supabase/rollbacks/283_security_l3_business_slug_rollback.sql

-- A. The reserved names (the list that validate_business_subdomain() had inline).
create or replace function public.reserved_business_labels()
returns text[]
language sql immutable set search_path = ''
as $$
  select array['www','app','api','admin','dashboard','mail','soporte','support','help','ayuda','static','cdn','assets','m','c','t','auth','login','pos','kds','superadmin','status','docs','blog','jchat','otunity']::text[]
$$;
comment on function public.reserved_business_labels() is
  'Host labels nobody can take as businesses.subdomain or businesses.slug. One list for both triggers.';
revoke all on function public.reserved_business_labels() from public;
grant execute on function public.reserved_business_labels() to anon, authenticated, service_role;

-- B. The subdomain trigger reads the shared list; format and errors are exactly the ones of the baseline (245).
create or replace function public.validate_business_subdomain()
returns trigger
language plpgsql set search_path = 'public'
as $$
begin
  if new.subdomain is null then return new; end if;
  new.subdomain := lower(new.subdomain);
  if new.subdomain !~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' then raise exception 'subdomain_invalid' using errcode = '22023'; end if;
  if new.subdomain = any (public.reserved_business_labels()) then
    raise exception 'subdomain_reserved' using errcode = '22023';
  end if;
  return new;
end;
$$;

-- C. A new or changed slug cannot be a reserved name. Existing rows keep working (UPDATE of another column does not fire it; a slug set to its own value passes).
create or replace function public.validate_business_slug()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.slug is not distinct from old.slug then return new; end if;
  if new.slug = any (public.reserved_business_labels()) then
    raise exception 'slug_reserved' using errcode = '22023';
  end if;
  return new;
end;
$$;

create or replace trigger trg_validate_business_slug
  before insert or update of slug on public.businesses
  for each row execute function public.validate_business_slug();

-- D. Format of the slug. Added NOT VALID (applies to new rows at once), then validated against the existing ones with a readable error.
do $$
declare
  v_bad    int;
  v_sample text;
begin
  if not exists (select 1 from pg_constraint where conname = 'businesses_slug_format' and conrelid = 'public.businesses'::regclass) then
    alter table public.businesses
      add constraint businesses_slug_format check (slug ~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$') not valid;
  end if;

  if exists (select 1 from pg_constraint where conname = 'businesses_slug_format' and conrelid = 'public.businesses'::regclass and not convalidated) then
    select count(*) into v_bad from public.businesses where slug !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$';
    if v_bad > 0 then
      select string_agg(format('%s (%L)', id, slug), ', ') into v_sample
        from (select id, slug from public.businesses where slug !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' order by id limit 5) s;
      raise exception 'businesses_slug_format: % existing business(es) have a slug that is not a valid host label; fix them and run this migration again. First rows: %', v_bad, v_sample
        using errcode = '23514';
    end if;
    alter table public.businesses validate constraint businesses_slug_format;
  end if;
end $$;
