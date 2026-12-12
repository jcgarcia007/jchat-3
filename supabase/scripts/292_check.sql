-- 292_check.sql — comprueba (solo lectura, sirve en local y en producción) que 292 está aplicada y no concedió de más.
-- Uso: docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/292_check.sql
-- Todas las filas deben tener ok = t.
with expected(col) as (values ('name_alt'),('description_alt'),('staff_details'),('staff_details_alt')),
     upd as (select column_name from information_schema.column_privileges
              where grantee = 'authenticated' and table_schema = 'public' and table_name = 'menu_items' and privilege_type = 'UPDATE'),
     updcat as (select column_name from information_schema.column_privileges
              where grantee = 'authenticated' and table_schema = 'public' and table_name = 'menu_categories' and privilege_type = 'UPDATE')
select 'authenticated tiene UPDATE en las 4 columnas nuevas de menu_items' as prueba,
       (select count(*) from upd join expected on column_name = col) = 4 as ok
union all select 'NO tiene UPDATE en image_url / sort / id / created_at / updated_at',
       not exists (select 1 from upd where column_name in ('image_url','sort','id','created_at','updated_at'))
union all select 'menu_categories sigue con UPDATE solo en icon, icon_url, is_published, name, sort',
       (select string_agg(column_name, ',' order by column_name) from updcat) = 'icon,icon_url,is_published,name,sort'
union all select 'las columnas de 095/154/286/par_level siguen con UPDATE (no se perdió ninguna)',
       (select count(*) from upd where column_name in ('category_id','business_id','name','description','price_cents','photo_url','dietary_tags','id_required','badge',
                                                         'is_available','is_published','stock_count','low_stock_threshold','options','images','station','sla','barcode','par_level','supplier_id')) = 20
union all select 'authenticated NO tiene UPDATE de tabla en menu_items',
       not has_table_privilege('authenticated', 'public.menu_items', 'UPDATE')
union all select 'anon NO tiene UPDATE ni INSERT en menu_items ni menu_categories',
       not (has_table_privilege('anon', 'public.menu_items', 'UPDATE') or has_table_privilege('anon', 'public.menu_items', 'INSERT')
         or has_table_privilege('anon', 'public.menu_categories', 'UPDATE') or has_table_privilege('anon', 'public.menu_categories', 'INSERT'));
