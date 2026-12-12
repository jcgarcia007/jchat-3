-- Rollback de 294: las notas vuelven a menu_items y SOLO entonces se borra la tabla. OJO: reabre la lectura pública de las notas internas.
-- Orden: quitar disparadores (si no, volverían a mover las notas), devolver valores, borrar tabla y función. Aplicarlo entero en una sola transacción.
drop trigger if exists trg_menu_items_staff_notes_update on public.menu_items;
drop trigger if exists trg_menu_items_staff_notes_insert on public.menu_items;
do $$ begin
  if to_regclass('public.menu_item_staff_notes') is not null then
    update public.menu_items m set staff_details = n.staff_details, staff_details_alt = n.staff_details_alt
      from public.menu_item_staff_notes n where n.menu_item_id = m.id;
  end if;
end $$;
drop table if exists public.menu_item_staff_notes;
drop function if exists public.menu_item_staff_notes_move();
