-- 307 · Límite de frecuencia por persona para mensajes del local, DMs, comentarios, follows y reportes (auditoría de seguridad 15-dic-2026, A2).
-- No destructiva de esquema e idempotente. Rollback: supabase/rollbacks/307_rate_limits_rollback.sql
--
-- Hasta ahora una sola cuenta con un script podía mandar miles de mensajes o DMs (cada DM dispara un push y cada foto una moderación con IA, que se
-- pagan), llenar la cola de reportes (los urgentes mandan email) o seguir a miles de personas. Supabase no limita por usuario.
--
-- Cómo funciona: un trigger BEFORE INSERT por tabla y por ventana cuenta las filas de QUIEN LLAMA (auth.uid()) en una ventana fija (date_bin) y, si
-- pasa del máximo, la inserción falla con  raise 'rate_limited' (errcode 42501, el mismo patrón que gift_rate_limit) y detail = el nombre del límite.
--   · Solo cuenta filas cuyo autor es quien llama (messages.user_id, dm_messages.sender_id, comments.user_id, follows.follower_id,
--     reports.reporter_id). Lo que escribe el sistema (cron, service_role, Edge Functions: auth.uid() nulo) o una RPC a nombre de otra persona
--     (accept_follow_request crea el follow del que pidió) no cuenta ni se bloquea.
--   · Límites holgados para el uso normal (un mensaje cada 2 s sostenido durante un minuto entero no lo frena):
--       messages      30 por minuto · 600 por hora
--       dm_messages   30 por minuto · 600 por hora
--       comments      15 por minuto · 200 por hora
--       follows       30 por minuto · 300 por hora
--       reports       10 por hora   · 30 por día
--   · Los contadores viven en rate_limit_counters (RLS sin políticas: solo el servidor) y cada llamada borra los de esa persona de hace más de 2 días,
--     así que no hace falta cron.
--   · Para cambiar un límite: create or replace trigger con otros argumentos (bucket, máximo, segundos de ventana, columna del autor).
-- La app actual muestra su error genérico de envío cuando choca con el límite; un texto propio («Vas muy rápido») es un cambio aparte de la app.

create table if not exists public.rate_limit_counters (
  user_id      uuid        not null,
  bucket       text        not null,
  window_start timestamptz not null,
  hits         integer     not null default 0,
  primary key (user_id, bucket, window_start)
);
alter table public.rate_limit_counters enable row level security;
revoke all on public.rate_limit_counters from public, anon, authenticated;
grant all on public.rate_limit_counters to service_role;

-- Suma un golpe al contador de (auth.uid(), bucket) en la ventana actual y falla si pasa del máximo. Sin auth.uid() no hace nada.
create or replace function public.rate_limit_hit(p_bucket text, p_max integer, p_window_seconds integer)
 returns void language plpgsql security definer set search_path to '' as $function$
declare
  v_uid    uuid := (select auth.uid());
  v_window interval;
  v_start  timestamptz;
  v_hits   integer;
begin
  if v_uid is null or p_bucket is null or p_max is null or p_window_seconds is null or p_window_seconds <= 0 then
    return;
  end if;
  v_window := make_interval(secs => p_window_seconds);
  v_start := date_bin(v_window, now(), timestamptz '2000-01-01 00:00:00+00');

  insert into public.rate_limit_counters as c (user_id, bucket, window_start, hits)
  values (v_uid, p_bucket, v_start, 1)
  on conflict (user_id, bucket, window_start) do update set hits = c.hits + 1
  returning c.hits into v_hits;

  -- Limpieza de esa persona: ventanas de hace más de 2 días (la más larga es de 1 día).
  delete from public.rate_limit_counters
   where user_id = v_uid and window_start < now() - interval '2 days';

  if v_hits > p_max then
    raise exception 'rate_limited' using errcode = '42501', detail = p_bucket,
      hint = 'Too many in a short time. Try again in a moment.';
  end if;
end
$function$;
revoke all on function public.rate_limit_hit(text, integer, integer) from public, anon, authenticated;
grant execute on function public.rate_limit_hit(text, integer, integer) to service_role;

-- Trigger genérico. Argumentos: bucket, máximo, segundos de la ventana, columna del autor en NEW.
-- Solo cuenta la fila si su autor es quien llama.
create or replace function public.rate_limit_trigger()
 returns trigger language plpgsql security definer set search_path to '' as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    return new;
  end if;
  if (to_jsonb(new) ->> tg_argv[3]) is distinct from v_uid::text then
    return new;
  end if;
  perform public.rate_limit_hit(tg_argv[0], tg_argv[1]::integer, tg_argv[2]::integer);
  return new;
end
$function$;
revoke all on function public.rate_limit_trigger() from public, anon, authenticated;

-- «a_» delante: los BEFORE triggers se ejecutan por orden alfabético y este va primero, antes del filtro de texto y de las guardas de media.
create or replace trigger a_rate_limit_minute before insert on public.messages
  for each row execute function public.rate_limit_trigger('messages_min', '30', '60', 'user_id');
create or replace trigger a_rate_limit_hour before insert on public.messages
  for each row execute function public.rate_limit_trigger('messages_hour', '600', '3600', 'user_id');

create or replace trigger a_rate_limit_minute before insert on public.dm_messages
  for each row execute function public.rate_limit_trigger('dm_min', '30', '60', 'sender_id');
create or replace trigger a_rate_limit_hour before insert on public.dm_messages
  for each row execute function public.rate_limit_trigger('dm_hour', '600', '3600', 'sender_id');

create or replace trigger a_rate_limit_minute before insert on public.comments
  for each row execute function public.rate_limit_trigger('comments_min', '15', '60', 'user_id');
create or replace trigger a_rate_limit_hour before insert on public.comments
  for each row execute function public.rate_limit_trigger('comments_hour', '200', '3600', 'user_id');

create or replace trigger a_rate_limit_minute before insert on public.follows
  for each row execute function public.rate_limit_trigger('follows_min', '30', '60', 'follower_id');
create or replace trigger a_rate_limit_hour before insert on public.follows
  for each row execute function public.rate_limit_trigger('follows_hour', '300', '3600', 'follower_id');

create or replace trigger a_rate_limit_hour before insert on public.reports
  for each row execute function public.rate_limit_trigger('reports_hour', '10', '3600', 'reporter_id');
create or replace trigger a_rate_limit_day before insert on public.reports
  for each row execute function public.rate_limit_trigger('reports_day', '30', '86400', 'reporter_id');
