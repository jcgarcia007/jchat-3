-- Comprobación de la 304 (solo lectura). Cada fila debe salir con ok = t.
select 'trigger AFTER DELETE por fila en dm_conversations' as check,
  exists (select 1 from pg_trigger t where t.tgrelid = 'public.dm_conversations'::regclass and t.tgname = 'dm_conversations_enqueue_media' and not t.tgisinternal
          and (t.tgtype & 1) = 1 and (t.tgtype & 2) = 0 and (t.tgtype & 8) = 8) as ok
union all
select 'la función del trigger es security definer, con search_path public, storage y sin permisos para anon/authenticated',
  (select p.prosecdef and p.proconfig = array['search_path=public, storage']
          and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute')
   from pg_proc p where p.oid = 'public.dm_conversations_enqueue_media()'::regprocedure)
union all
select 'chat_media_paths_in_use conoce dm-media',
  pg_get_functiondef('public.chat_media_paths_in_use(text,text[])'::regprocedure) like '%dm_messages%'
union all
select 'chat_media_paths_in_use sigue solo para service_role',
  has_function_privilege('service_role', 'public.chat_media_paths_in_use(text,text[])', 'execute')
  and not has_function_privilege('authenticated', 'public.chat_media_paths_in_use(text,text[])', 'execute')
  and not has_function_privilege('anon', 'public.chat_media_paths_in_use(text,text[])', 'execute');

-- md5 del cuerpo (prosrc) para comparar con el informe:
select p.proname, md5(p.prosrc) as md5_prosrc from pg_proc p
 where p.oid in ('public.dm_conversations_enqueue_media()'::regprocedure, 'public.chat_media_paths_in_use(text,text[])'::regprocedure)
 order by 1;
