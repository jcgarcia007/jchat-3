-- 292: el dueño vuelve a poder guardar un producto del menú desde el panel (permisos de columna que faltaban en menu_items).
-- Fallo (producción, 2026-12-11): web/app/dashboard/menu/page.tsx guarda con UPDATE menu_items SET <todo el formulario>. Los permisos de
--   `authenticated` sobre esa tabla son por columna (allowlist de la 095, 2026-07-25) y la 095 se escribió ANTES de que el formulario enviara
--   staff_details / staff_details_alt (2026-08-05) y name_alt / description_alt (2026-08-10): nadie les dio UPDATE. Postgres rechaza la sentencia
--   ENTERA si una sola columna no tiene permiso (403, 42501), así que se cae CUALQUIER edición de un producto. Mismo patrón que ya arreglaron a mano en
--   producción la «154_grant_new_menu_item_columns» (images, station, sla; no está en el repo) y la 286 (supplier_id).
-- Qué: UPDATE por columna para estas cuatro, y nada más. La política «menu_items: business owner manage» y la restrictiva «l1 same business update» (280)
--   siguen filtrando las filas: el dueño solo cambia productos de SU local.
--   · name_alt           → editor de producto (nombre en el segundo idioma)
--   · description_alt    → editor de producto (descripción en el segundo idioma; también la rellena el botón «traducir» y el asistente de menús al crear)
--   · staff_details      → editor de producto (notas del mesero, plan Pro)
--   · staff_details_alt  → editor de producto (notas del mesero, segundo idioma)
-- Qué NO se concede (el panel no las escribe en UPDATE): image_url (columna heredada; la portada es photo_url y la galería menu_item_photos),
--   sort (el panel solo lo fija al CREAR; no hay reordenar productos), id / created_at / updated_at (los pone la base: trg_menu_items_updated_at),
--   menu_categories.name_alt (ningún formulario del panel la escribe; el INSERT sí la tiene).
-- Idempotente (GRANT repetido no hace nada), sin DROP ni datos. Rollback: supabase/rollbacks/292_menu_items_owner_update_grants_rollback.sql
--   (volver atrás reintroduce el fallo). Prueba local: supabase/scripts/292_check.sql y supabase/scripts/test_292_local.sh.

grant update (name_alt, description_alt, staff_details, staff_details_alt) on public.menu_items to authenticated;
