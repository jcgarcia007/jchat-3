-- E6j · 308: comprobación posterior a aplicar la migración (solo lectura). Cada fila debe ser «t»; los md5 se comparan con los del informe.
select 'las 19 restricciones existen y están validadas' as comprobacion, count(*) = 19 as ok from pg_constraint
 where convalidated and connamespace = 'public'::regnamespace and conname in (
  'messages_media_url_too_long','messages_media_url_control_chars','messages_metadata_too_large',
  'dm_messages_media_url_too_long','dm_messages_media_url_control_chars','dm_messages_voice_url_too_long','dm_messages_voice_url_control_chars',
  'posts_media_urls_one_dimension','posts_media_urls_too_many_media','posts_media_url_too_long','posts_media_url_control_chars','stories_media_url_too_long','stories_media_url_control_chars',
  'users_avatar_url_too_long','users_avatar_url_control_chars','users_cover_url_too_long','users_cover_url_control_chars',
  'match_photos_path_too_long','match_photos_path_control_chars')
union all select 'los clientes pueden ejecutar las funciones de las listas',
  has_function_privilege('authenticated', 'private.media_urls_within_limit(text[])', 'execute') and has_function_privilege('service_role', 'private.media_urls_within_limit(text[])', 'execute')
  and has_function_privilege('authenticated', 'private.media_urls_without_control_chars(text[])', 'execute') and has_function_privilege('service_role', 'private.media_urls_without_control_chars(text[])', 'execute')
union all select 'una lista de 11 o una dirección de 2049 no pasan la función', private.media_urls_within_limit(array[repeat('a', 2048)]) and not private.media_urls_within_limit(array[repeat('a', 2049)])
  and not private.media_urls_without_control_chars(array['a' || chr(9)]);
select p.oid::regprocedure as funcion, md5(p.prosrc) as md5_prosrc from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'private' and p.proname in ('media_urls_within_limit','media_urls_without_control_chars') order by 1;
