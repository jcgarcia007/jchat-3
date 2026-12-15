-- Comprobación de la 306 (solo lectura). Cada fila debe salir con ok = t.
select 'mismas columnas en el mismo orden' as check,
  (select array_agg(attname::text order by attnum) from pg_attribute where attrelid = 'public.public_profiles'::regclass and attnum > 0 and not attisdropped)
  = array['id','username','display_name','avatar_url','cover_url','bio','city','profile_theme_id','is_verified','is_private','created_at'] as ok
union all
select 'anon no la lee, authenticated sí',
  not has_table_privilege('anon', 'public.public_profiles', 'select') and has_table_privilege('authenticated', 'public.public_profiles', 'select')
union all
select 'la vista usa can_view_profile y showCity', pg_get_viewdef('public.public_profiles'::regclass) like '%can_view_profile%'
  and pg_get_viewdef('public.public_profiles'::regclass) like '%showCity%'
union all
select 'md5 de la definición = e82df9095ceaa66efd1047feeab0222d (local)', md5(pg_get_viewdef('public.public_profiles'::regclass)) = 'e82df9095ceaa66efd1047feeab0222d';
