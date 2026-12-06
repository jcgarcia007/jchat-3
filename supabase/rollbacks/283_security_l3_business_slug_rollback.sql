-- Rollback de 283. DESTRUCTIVO: lo ejecuta Juan en el SQL Editor. Quita el CHECK y el trigger del slug y devuelve
-- validate_business_subdomain() a su cuerpo del baseline (245) con la lista inline; después borra la lista compartida.

alter table public.businesses drop constraint if exists businesses_slug_format;
drop trigger if exists trg_validate_business_slug on public.businesses;
drop function if exists public.validate_business_slug();

CREATE OR REPLACE FUNCTION "public"."validate_business_subdomain"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $_$
begin
  if new.subdomain is null then return new; end if;
  new.subdomain := lower(new.subdomain);
  if new.subdomain !~ '^[a-z0-9]([a-z0-9-]{1,28}[a-z0-9])$' then raise exception 'subdomain_invalid' using errcode = '22023'; end if;
  if new.subdomain in ('www','app','api','admin','dashboard','mail','soporte','support','help','ayuda','static','cdn','assets','m','c','t','auth','login','pos','kds','superadmin','status','docs','blog','jchat','otunity') then
    raise exception 'subdomain_reserved' using errcode = '22023';
  end if;
  return new;
end;
$_$;

drop function if exists public.reserved_business_labels();
