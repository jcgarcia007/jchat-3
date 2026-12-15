-- JChat 3.0 — E6e (2026-12-15): los archivos de una conversación de DM se borran cuando la conversación se borra, sean de quien sean.
-- ESTADO: NO APLICADA (la aplica Juan Carlos por MCP cuando diga "aplica 304"; antes se despliega la función chat-media-purge, ver «Despliegue»).
-- Reversión: supabase/rollbacks/304_dm_media_purge_on_conversation_delete_rollback.sql · Comprobación: supabase/scripts/304_check.sql
-- Pruebas locales: supabase/scripts/test_304_local.sh (SQL, una transacción con ROLLBACK) y supabase/scripts/test_304_e2e_local.mjs (delete-account y chat-media-purge reales).
-- Idempotente y no destructiva de esquema (CREATE OR REPLACE, create or replace trigger, ON CONFLICT DO NOTHING); no toca datos al aplicarse.
--
-- Problema (visto en local el 2026-12-15, con la función delete-account real): al eliminar la cuenta de A, sus conversaciones caen en cascada
-- (dm_conversations.user_a / user_b ON DELETE CASCADE → dm_messages). delete-account solo purga la carpeta de A de dm-media
-- (storage_user_object_paths, 258: {conversación}/{A}/…); los archivos que B envió en esas conversaciones ({conversación}/{B}/…) se quedan en el bucket
-- sin ninguna fila que los referencie, para siempre. Lo mismo pasa con cualquier otro borrado de una conversación (chats efímeros de Match al salir
-- del local: match_wipe_user_venue, venue_exits_purge, match_remove_pair). Tampoco los encontraría storage_orphans_cleanup.mjs: busca carpetas de
-- personas que ya no existen y la carpeta de B sí existe.
--
-- Qué hace (reutiliza la cola chat_media_purge_queue y la función chat-media-purge de la 278; no hay mecanismo nuevo):
--   A. chat_media_paths_in_use(): el cuerpo de la 278 más una rama para dm-media (un dm_messages vivo que referencia la ruta en media_url o voice_url).
--      Las ramas de reportes en hold (snapshot) ya valen para cualquier bucket: un archivo reportado en hold NO se borra.
--   B. Trigger AFTER DELETE por fila en dm_conversations: encola en chat_media_purge_queue cada objeto de dm-media de la carpeta de la conversación
--      (se lee de storage.objects, la fuente de verdad; no de dm_messages, que la cascada ya borró o está borrando), sea de quien sea. NO borra nada y
--      NUNCA hace fallar el borrado de la conversación ni el de la cuenta: si el encolado falla, avisa con un WARNING y el borrado sigue (lo que quede
--      lo recoge la consulta de huérfanos, supabase/scripts/304_orphans_readonly.sql). Es una sola sentencia con índice por conversación.
--   El borrado real lo hace la edge function chat-media-purge (API de Storage; nunca delete from storage.objects), que comprueba chat_media_paths_in_use
--   antes de borrar y deja la fila fuera de la cola si el archivo sigue en uso.
--
-- No cambia: delete-account (su purga síncrona de la carpeta de A y la copia de evidencia (272) siguen igual), las políticas de storage, las RLS.
-- Evidencia: un archivo de B reportado en hold NO se borra (queda en dm-media; el snapshot del reporte conserva el cuerpo y la ruta). Los mensajes de la
-- conversación sí desaparecen con la cascada; ver el informe E6e, «evidencia retenida».
--
-- Despliegue (Juan): 1) supabase functions deploy chat-media-purge --project-ref klfsgcfoahdtkojyqspd --no-verify-jwt   2) aplicar 304   3) merge.
-- Con la función vieja desplegada, las filas dm-media de la cola quedarían como 'invalid_row' (inofensivo, pero no se borrarían): por eso la función va antes.

-- ───────── A. chat_media_paths_in_use: + dm-media ─────────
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
    select m.media_url from public.dm_messages m where p_bucket = 'dm-media' and m.media_url = any (p_paths)
    union all
    select m.voice_url from public.dm_messages m where p_bucket = 'dm-media' and m.voice_url = any (p_paths)
    union all
    select p from unnest(p_paths) p
     where exists (select 1 from public.reports r
                    where r.snapshot is not null
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
                      and strpos(r.snapshot::text, p) > 0)
    union all
    -- Reporte automático de la moderación de fotos de DM (dm_photo_set_verdict): su snapshot lleva conversation_id pero NO la ruta. Mientras esté en hold
    -- se conserva toda la carpeta de esa conversación en dm-media (conservador; revisión independiente E6e, hallazgo 1).
    select p from unnest(p_paths) p
     where p_bucket = 'dm-media'
       and exists (select 1 from public.reports r
                    where r.content_type = 'dm_message'
                      and r.snapshot is not null
                      and r.snapshot ->> 'conversation_id' = split_part(p, '/', 1)
                      and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url') is null  -- los reportes de usuario ya llevan la ruta exacta: retienen solo su archivo
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at))
  ) u
  where u.p = any (p_paths);
$$;
revoke all on function public.chat_media_paths_in_use(text, text[]) from public, anon, authenticated;
grant execute on function public.chat_media_paths_in_use(text, text[]) to service_role;

-- ───────── B. Al borrarse una conversación, sus archivos van a la cola ─────────
-- Las rutas de dm-media son {conversación}/{persona}/{archivo}: todo lo de la conversación está en el rango [«{id}/», «{id}0») (el «0» sigue al «/»).
-- COLLATE "C" para usar el índice idx_objects_bucket_id_name de Storage.
create or replace function public.dm_conversations_enqueue_media() returns trigger
language plpgsql security definer set search_path = public, storage
as $$
begin
  begin
    insert into public.chat_media_purge_queue (bucket, path)
    select o.bucket_id, o.name
      from storage.objects o
     where o.bucket_id = 'dm-media'
       and o.name collate "C" >= old.id::text || '/'
       and o.name collate "C" <  old.id::text || '0'
    on conflict (bucket, path) do nothing;
  exception when others then
    -- Nunca se bloquea el borrado de una conversación (ni el de una cuenta) por esto.
    raise warning 'dm_conversations_enqueue_media: could not queue the files of conversation % (sqlstate %)', old.id, sqlstate;
  end;
  return old;
end;
$$;
revoke all on function public.dm_conversations_enqueue_media() from public, anon, authenticated;

create or replace trigger dm_conversations_enqueue_media
  after delete on public.dm_conversations
  for each row execute function public.dm_conversations_enqueue_media();
