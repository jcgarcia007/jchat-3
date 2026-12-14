-- Comprobación de la 302 (solo lectura). Cada fila debe salir con ok = t.
select 'la auxiliar existe y está cerrada' as check,
  not has_function_privilege('authenticated', 'public.venue_nick_clashes_shown(uuid,uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.venue_nick_clashes_shown(uuid,uuid,text)', 'execute') as ok
union all
select 'elegir y entrar la usan', (select bool_and(p.prosrc ~ 'venue_nick_clashes_shown') from pg_proc p where p.oid in
  ('public.set_venue_identity(uuid,text,text)'::regprocedure, 'public.venue_identity_on_entry()'::regprocedure))
union all
select 'permisos como antes', has_function_privilege('authenticated', 'public.set_venue_identity(uuid,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.set_venue_identity(uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.venue_identity_on_entry()', 'execute')
union all
select 'comprobación al entrar', exists (select 1 from pg_trigger where tgname = 'trg_venue_identity_on_entry' and tgrelid = 'public.room_geo_presence'::regclass and tgenabled = 'O');
