-- 294_check.sql — comprueba (solo lectura, sirve en local y en producción) que 294 está aplicada. Todas las filas deben tener ok = t.
-- Uso: docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/294_check.sql
select 'la tabla de notas existe con RLS' as prueba, coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.menu_item_staff_notes')), false) as ok
union all select 'anon sin ningún permiso sobre la tabla',
       not (has_table_privilege('anon', 'public.menu_item_staff_notes', 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
            or has_any_column_privilege('anon', 'public.menu_item_staff_notes', 'SELECT, INSERT, UPDATE'))
union all select 'authenticated: solo SELECT/INSERT/UPDATE/DELETE', not has_table_privilege('authenticated', 'public.menu_item_staff_notes', 'TRUNCATE, REFERENCES, TRIGGER')
       and has_table_privilege('authenticated', 'public.menu_item_staff_notes', 'SELECT')
union all select 'cuatro políticas, todas para authenticated',
       (select count(*) = 4 and bool_and(roles = '{authenticated}') from pg_policies where schemaname = 'public' and tablename = 'menu_item_staff_notes')
union all select 'los dos disparadores están activos',
       (select count(*) from pg_trigger where tgrelid = 'public.menu_items'::regclass and tgname like 'trg_menu_items_staff_notes%' and tgenabled = 'O') = 2
union all select 'ninguna nota queda en menu_items',
       not exists (select 1 from public.menu_items where staff_details is not null or staff_details_alt is not null)
union all select 'menu_items conserva SELECT de las dos columnas (select * sigue funcionando)',
       has_column_privilege('anon', 'public.menu_items', 'staff_details', 'SELECT') and has_column_privilege('anon', 'public.menu_items', 'staff_details_alt', 'SELECT');
