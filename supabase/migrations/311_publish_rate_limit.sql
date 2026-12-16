-- E6l · 311: límite de ritmo al publicar (publicaciones, historias, mensajes de sala y directos). Solo para sesiones de cliente, por INSERT directo
-- o por una RPC (mira el rol del JWT, no el rol de la base): service_role, semillas y funciones del servidor no se frenan. Cuenta sobre las filas
-- que ya hay; sin tabla nueva. Error estable: «rate_limit» (P0001; no 42501, que la app muestra como «no tienes permiso»). No destructiva y repetible.
--   publicaciones: 5 por minuto y 40 en 24 h · historias: 10 por minuto y 60 en 24 h · mensajes de sala y directos: 40 por minuto
set local lock_timeout = '5s';

create index if not exists posts_user_created_idx on public.posts (user_id, created_at);
create index if not exists stories_user_created_idx on public.stories (user_id, created_at);
create index if not exists messages_user_created_idx on public.messages (user_id, created_at);
create index if not exists dm_messages_sender_created_idx on public.dm_messages (sender_id, created_at);

create or replace function private.publish_rate_limit() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_minute integer; v_day integer; v_over boolean := false;
begin
  if coalesce(auth.role(), '') not in ('authenticated', 'anon') or v_uid is null then return new; end if;
  new.created_at := now();  -- la fecha la pone el servidor: si no, fechar hacia atrás esquivaría el límite
  v_minute := tg_argv[0]::integer;
  v_day := tg_argv[1]::integer;
  -- las peticiones simultáneas de UNA persona se cuentan en serie; a las demás no les afecta
  perform pg_advisory_xact_lock(hashtextextended('publish:' || tg_table_name || ':' || v_uid::text, 0));
  if tg_table_name = 'posts' then
    v_over := (select count(*) from (select 1 from public.posts where user_id = v_uid and created_at > now() - interval '1 minute' limit v_minute) x) >= v_minute
      or (v_day > 0 and (select count(*) from (select 1 from public.posts where user_id = v_uid and created_at > now() - interval '24 hours' limit v_day) x) >= v_day);
  elsif tg_table_name = 'stories' then
    v_over := (select count(*) from (select 1 from public.stories where user_id = v_uid and created_at > now() - interval '1 minute' limit v_minute) x) >= v_minute
      or (v_day > 0 and (select count(*) from (select 1 from public.stories where user_id = v_uid and created_at > now() - interval '24 hours' limit v_day) x) >= v_day);
  elsif tg_table_name = 'messages' then
    v_over := (select count(*) from (select 1 from public.messages where user_id = v_uid and created_at > now() - interval '1 minute' limit v_minute) x) >= v_minute;
  elsif tg_table_name = 'dm_messages' then
    v_over := (select count(*) from (select 1 from public.dm_messages where sender_id = v_uid and created_at > now() - interval '1 minute' limit v_minute) x) >= v_minute;
  end if;
  if v_over then raise exception 'rate_limit' using errcode = 'P0001'; end if;
  return new;
end;
$$;
revoke all on function private.publish_rate_limit() from public, anon, authenticated, service_role;

create or replace trigger trg_publish_rate_limit before insert on public.posts for each row execute function private.publish_rate_limit('5', '40');
create or replace trigger trg_publish_rate_limit before insert on public.stories for each row execute function private.publish_rate_limit('10', '60');
create or replace trigger trg_publish_rate_limit before insert on public.messages for each row execute function private.publish_rate_limit('40', '0');
create or replace trigger trg_publish_rate_limit before insert on public.dm_messages for each row execute function private.publish_rate_limit('40', '0');
