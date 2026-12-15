-- Vuelta atrás de la 304: quita el trigger que encola los archivos de una conversación borrada y deja chat_media_paths_in_use con el cuerpo de la 278
-- (sin la rama de dm-media). No toca datos: las filas dm-media que ya estén en chat_media_purge_queue se procesan igual mientras la función
-- chat-media-purge nueva siga desplegada; con la vieja quedarían como 'invalid_row' (inofensivo) y no se borrarían.
drop trigger if exists dm_conversations_enqueue_media on public.dm_conversations;
drop function if exists public.dm_conversations_enqueue_media();

create or replace function public.chat_media_paths_in_use(p_bucket text, p_paths text[])
returns setof text
language sql stable security definer set search_path = public
as $$
  select distinct u.p
  from (
    select substring(m.media_url from '/post-media/(.+)$') as p
      from public.messages m where p_bucket = 'post-media' and m.media_url like '%/post-media/%'
    union all
    select substring(x from '/post-media/(.+)$')
      from public.posts po cross join lateral unnest(po.media_urls) x where p_bucket = 'post-media' and x like '%/post-media/%'
    union all
    select m.media_url from public.messages m where p_bucket = 'voice-notes' and m.media_url = any (p_paths)
    union all
    select p from unnest(p_paths) p
     where exists (select 1 from public.reports r
                    where r.snapshot is not null
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
                      and strpos(r.snapshot::text, p) > 0)
  ) u
  where u.p = any (p_paths);
$$;
revoke all on function public.chat_media_paths_in_use(text, text[]) from public, anon, authenticated;
grant execute on function public.chat_media_paths_in_use(text, text[]) to service_role;
