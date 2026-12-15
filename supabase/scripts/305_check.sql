-- E6f · 305: comprobación posterior a aplicar la migración (solo lectura). Cada fila debe ser «t»; el md5 se compara con el del informe.
select 'dm_photo_set_verdict guarda media_url' as comprobacion, (select prosrc like '%v_media%' and prosrc like '%''media_url'', v_media%' from pg_proc where oid = 'public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure) as ok
union all select 'user_held_evidence tiene la red de seguridad', (select prosrc like '%legacy%' and prosrc like '%storage_user_object_paths%' from pg_proc where oid = 'public.user_held_evidence(uuid)'::regprocedure)
union all select 'chat_media_paths_in_use retiene la carpeta solo de reportes sin ruta con marca media', (select prosrc like '%(r.snapshot -> ''media'') is not null%' from pg_proc where oid = 'public.chat_media_paths_in_use(text,text[])'::regprocedure)
union all select 'retention_purge encola los originales de dm-media', (select prosrc like '%chat_media_purge_queue%' and prosrc like '%evidence_purge_queue%' from pg_proc where oid = 'public.retention_purge()'::regprocedure)
union all select 'permisos: solo service_role ejecuta las cuatro', (select bool_and(has_function_privilege('service_role', f, 'execute') and not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute')) from unnest(array['public.dm_photo_set_verdict(uuid,text,jsonb)','public.user_held_evidence(uuid)','public.chat_media_paths_in_use(text,text[])','public.retention_purge()']) f)
union all select 'report-evidence sigue privado', (select public = false from storage.buckets where id = 'report-evidence');
select p.proname, md5(p.prosrc) as md5_prosrc from pg_proc p
 where p.oid in ('public.dm_photo_set_verdict(uuid,text,jsonb)'::regprocedure, 'public.user_held_evidence(uuid)'::regprocedure, 'public.chat_media_paths_in_use(text,text[])'::regprocedure, 'public.retention_purge()'::regprocedure)
 order by 1;
