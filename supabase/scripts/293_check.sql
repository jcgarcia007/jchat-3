-- 293_check.sql — comprueba (solo lectura, sirve en local y en producción) que 293 está aplicada y no cambió grants. Todas las filas deben tener ok = t.
-- Uso: docker exec -i supabase_db_jchat-local psql -U postgres -d postgres -f - < supabase/scripts/293_check.sql
with f as (select proname, prosrc, prosecdef, proacl::text as acl, proconfig::text as cfg from pg_proc
            where pronamespace = 'public'::regnamespace and proname in ('report_content','admin_hide_content','admin_report_content_exists'))
select 'las tres funciones existen, una sola firma cada una, SECURITY DEFINER y search_path=public' as prueba,
       (select count(*) from f where prosecdef and cfg = '{search_path=public}') = 3 and (select count(*) from f) = 3 as ok
union all select 'las tres mencionan review', (select count(*) from f where prosrc like '%''review''%') = 3
union all select 'EXECUTE: authenticated y service_role sí; anon y PUBLIC no',
       (select bool_and(acl = '{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}') from f)
union all select 'report_content sigue aceptando los seis tipos anteriores',
       (select prosrc like '%''user'',''post'',''comment'',''message'',''dm_message'',''story'',''review''%' from f where proname = 'report_content')
union all select 'authenticated sigue sin UPDATE de reviews.status', not has_column_privilege('authenticated', 'public.reviews', 'status', 'UPDATE');
