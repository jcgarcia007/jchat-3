-- 294: las notas internas del menú (staff_details, staff_details_alt) salen del alcance público.
-- Fallo (producción, 2026-12-12): anon y authenticated tienen SELECT de esas columnas y «menu_items: public read» deja leer todo producto publicado:
--   cualquiera con la clave pública leía las notas internas de cualquier local. No se puede hacer REVOKE de columna: la app instalada y el panel usan
--   select('*') sobre menu_items y fallarían enteros (42501).
-- Qué: las notas viven en public.menu_item_staff_notes (lee: dueño y personal aceptado; escribe: dueño) y las columnas viejas quedan SIEMPRE vacías.
--   Un panel viejo que siga guardando en menu_items no pierde nada: el disparador mueve lo que llegue con valor. Lo vacío o nulo no borra notas.
--   INSERT: se mueve en un disparador AFTER (la fila ya existe y pasó RLS). Un BEFORE INSERT escribiría también para filas que luego chocan
--   (ON CONFLICT) y dejaría a otro local pisar la nota de un producto ajeno usando su id. UPDATE: BEFORE (una sola escritura de la fila).
-- No borra columnas ni toca los GRANT de menu_items. Idempotente. Rollback: supabase/rollbacks/294_menu_item_staff_notes_rollback.sql
-- Comprobación: supabase/scripts/294_check.sql · Prueba local: supabase/scripts/test_294_local.sh

create table if not exists public.menu_item_staff_notes (
  menu_item_id      uuid primary key references public.menu_items (id) on delete cascade,
  business_id       uuid not null references public.businesses (id) on delete cascade,
  staff_details     text,
  staff_details_alt text,
  updated_at        timestamptz not null default now()
);
create index if not exists menu_item_staff_notes_business_idx on public.menu_item_staff_notes (business_id);
alter table public.menu_item_staff_notes enable row level security;
revoke all on public.menu_item_staff_notes from public, anon, authenticated;
grant select, insert, update, delete on public.menu_item_staff_notes to authenticated;
grant all on public.menu_item_staff_notes to service_role;

do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'menu_item_staff_notes' and policyname = 'staff notes: venue read') then
    create policy "staff notes: venue read" on public.menu_item_staff_notes for select to authenticated
      using (public.is_venue_staff(business_id, (select auth.uid())));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'menu_item_staff_notes' and policyname = 'staff notes: owner insert') then
    create policy "staff notes: owner insert" on public.menu_item_staff_notes for insert to authenticated
      with check (public.owns_business(business_id)
                  and exists (select 1 from public.menu_items m where m.id = menu_item_id and m.business_id = menu_item_staff_notes.business_id));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'menu_item_staff_notes' and policyname = 'staff notes: owner update') then
    create policy "staff notes: owner update" on public.menu_item_staff_notes for update to authenticated
      using (public.owns_business(business_id))
      with check (public.owns_business(business_id)
                  and exists (select 1 from public.menu_items m where m.id = menu_item_id and m.business_id = menu_item_staff_notes.business_id));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'menu_item_staff_notes' and policyname = 'staff notes: owner delete') then
    create policy "staff notes: owner delete" on public.menu_item_staff_notes for delete to authenticated
      using (public.owns_business(business_id));
  end if;
end $$;

create or replace function public.menu_item_staff_notes_move() returns trigger
  language plpgsql security definer set search_path = public as $$
declare
  v_note text := case when btrim(coalesce(new.staff_details, '')) <> '' then new.staff_details end;
  v_alt  text := case when btrim(coalesce(new.staff_details_alt, '')) <> '' then new.staff_details_alt end;
begin
  if v_note is not null or v_alt is not null then
    insert into public.menu_item_staff_notes as n (menu_item_id, business_id, staff_details, staff_details_alt)
    values (new.id, new.business_id, v_note, v_alt)
    on conflict (menu_item_id) do update
      set staff_details     = coalesce(excluded.staff_details, n.staff_details),
          staff_details_alt = coalesce(excluded.staff_details_alt, n.staff_details_alt),
          business_id       = excluded.business_id,
          updated_at        = now();
  end if;
  if tg_when = 'BEFORE' then
    if new.business_id is distinct from old.business_id then
      update public.menu_item_staff_notes set business_id = new.business_id where menu_item_id = new.id;
    end if;
    new.staff_details := null;
    new.staff_details_alt := null;
    return new;
  end if;
  -- AFTER INSERT: vaciar la fila recién creada (el disparador BEFORE UPDATE ve valores nulos y no toca la nota)
  update public.menu_items set staff_details = null, staff_details_alt = null where id = new.id;
  return null;
end $$;
revoke all on function public.menu_item_staff_notes_move() from public, anon, authenticated;

create or replace trigger trg_menu_items_staff_notes_update
  before update of staff_details, staff_details_alt, business_id on public.menu_items
  for each row execute function public.menu_item_staff_notes_move();
create or replace trigger trg_menu_items_staff_notes_insert
  after insert on public.menu_items
  for each row when (new.staff_details is not null or new.staff_details_alt is not null)
  execute function public.menu_item_staff_notes_move();

-- Copia y vaciado. Los disparadores ya están puestos: el UPDATE siguiente manda valores nulos y no toca la tabla nueva. Los otros disparadores de
-- menu_items: trg_menu_items_updated_at (mueve updated_at de las filas con notas) y trg_notify_low_stock (solo UPDATE OF stock_count: no se dispara).
insert into public.menu_item_staff_notes (menu_item_id, business_id, staff_details, staff_details_alt)
select id, business_id, staff_details, staff_details_alt from public.menu_items
 where coalesce(staff_details, '') <> '' or coalesce(staff_details_alt, '') <> ''
on conflict (menu_item_id) do nothing;

update public.menu_items set staff_details = null, staff_details_alt = null
 where staff_details is not null or staff_details_alt is not null;
