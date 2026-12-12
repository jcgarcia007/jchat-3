-- Rollback de 292: quita el UPDATE por columna que concedió. Efecto: el dueño deja de poder guardar productos desde el panel (vuelve el 403).
revoke update (name_alt, description_alt, staff_details, staff_details_alt) on public.menu_items from authenticated;
