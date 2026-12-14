-- Comprobación de la 301 (solo lectura). Cada fila debe salir con ok = t.
select 'tabla con RLS y sin permisos de cliente' as check, (select relrowsecurity from pg_class where oid = 'public.venue_identities'::regclass)
  and not has_table_privilege('authenticated', 'public.venue_identities', 'select, insert, update, delete') and not has_table_privilege('anon', 'public.venue_identities', 'select, insert, update, delete') as ok
union all
select 'la app puede elegir y leer nombres', has_function_privilege('authenticated', 'public.set_venue_identity(uuid,text,text)', 'execute') and has_function_privilege('authenticated', 'public.my_venue_identity(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.venue_names(uuid,uuid[])', 'execute') and has_function_privilege('authenticated', 'public.venue_staff_names(uuid,uuid[])', 'execute')
union all
select 'anónimo no', not has_function_privilege('anon', 'public.set_venue_identity(uuid,text,text)', 'execute') and not has_function_privilege('anon', 'public.my_venue_identity(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.venue_names(uuid,uuid[])', 'execute') and not has_function_privilege('anon', 'public.venue_staff_names(uuid,uuid[])', 'execute')
union all
select 'las internas no son de cliente', not has_function_privilege('authenticated', 'public.venue_shown(uuid,uuid,uuid)', 'execute') and not has_function_privilege('authenticated', 'public.venue_is_present(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.venue_push_name(uuid,uuid)', 'execute') and has_function_privilege('service_role', 'public.venue_push_name(uuid,uuid)', 'execute')
union all
select 'comprobación al entrar', exists (select 1 from pg_trigger where tgname = 'trg_venue_identity_on_entry' and tgrelid = 'public.room_geo_presence'::regclass and tgenabled = 'O')
union all
select 'las listas, Match, regalos y reportes usan el nombre del local', (select bool_and(pg_get_functiondef(p.oid) ~ 'venue_shown') from pg_proc p where p.oid in
  ('public.room_present_people(uuid)'::regprocedure, 'public.room_people_tables(uuid)'::regprocedure, 'public.match_card(uuid,uuid,uuid)'::regprocedure, 'public.gift_offer_view(uuid)'::regprocedure, 'public.report_content(text,uuid,text,text)'::regprocedure))
union all
select 'permisos de las redefinidas como antes', has_function_privilege('authenticated', 'public.room_present_people(uuid)', 'execute') and not has_function_privilege('anon', 'public.room_present_people(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.report_content(text,uuid,text,text)', 'execute') and has_function_privilege('authenticated', 'public.gift_offer_view(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.match_card(uuid,uuid,uuid)', 'execute');
