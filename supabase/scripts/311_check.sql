-- E6l · 311: precheck y comprobación (solo lectura).
-- ANTES de aplicar: cuántas personas habrían tocado los límites en los últimos 30 días (debe ser 0 o solo cuentas de prueba).
select t as tabla, count(*) as ventanas_sobre_el_limite from (
  select 'posts por minuto' as t from public.posts where created_at > now() - interval '30 days' group by user_id, date_trunc('minute', created_at) having count(*) > 5
  union all select 'posts por día' from public.posts where created_at > now() - interval '30 days' group by user_id, date_trunc('day', created_at) having count(*) > 40
  union all select 'historias por minuto' from public.stories where created_at > now() - interval '30 days' group by user_id, date_trunc('minute', created_at) having count(*) > 10
  union all select 'mensajes de sala por minuto' from public.messages where created_at > now() - interval '30 days' group by user_id, date_trunc('minute', created_at) having count(*) > 40
  union all select 'directos por minuto' from public.dm_messages where created_at > now() - interval '30 days' group by sender_id, date_trunc('minute', created_at) having count(*) > 40
) x group by t;
-- DESPUÉS: debe dar t
select 'cuatro disparadores de límite de ritmo' as comprobacion, count(*) = 4 as ok from pg_trigger where tgname = 'trg_publish_rate_limit' and tgenabled = 'O';
select 'md5' as comprobacion, md5(prosrc) from pg_proc where proname = 'publish_rate_limit';
