-- E6e · 304: archivos de dm-media huérfanos que ya existen. SOLO LECTURA (un select; no escribe, no encola, no borra). Para que la ejecute Planning
-- en producción (MCP, execute_sql). La limpieza sería una tarea aparte con el sí de Juan: ver el informe E6e, «Huérfanos que ya existen».
--
-- Un objeto de dm-media es huérfano cuando NINGÚN dm_messages lo referencia (media_url o voice_url) y NINGÚN reporte en hold lo contiene (la misma regla
-- que chat_media_paths_in_use: report_in_hold sobre reports.snapshot, 272/278). Los de menos de 1 hora se ignoran (una subida en curso).
-- Se separan por qué huérfano es:
--   conversacion_borrada   la carpeta {conversación} ya no tiene fila en dm_conversations: el caso de este arreglo (la otra persona de una cuenta eliminada, o un
--                          chat efímero de Match borrado). No hay forma de que un mensaje vuelva a referenciarlos: son seguros de borrar.
--   conversacion_viva      la conversación existe pero ningún mensaje referencia el archivo (una subida cuyo mensaje no llegó a enviarse). Revisar antes; no son de este arreglo.
--   retenido_por_reporte   (solo informativo, NO es huérfano) referenciado solo por un reporte en hold: no se debe borrar.
-- Devuelve una fila por categoría: cuántos objetos, cuántos bytes, el más antiguo y el más nuevo.
with objs as (
  select o.name, o.created_at, coalesce((o.metadata ->> 'size')::bigint, 0) as bytes,
         split_part(o.name, '/', 1) as conv
    from storage.objects o
   where o.bucket_id = 'dm-media'
     and o.created_at < now() - interval '1 hour'
), held_reports as (
  select r.snapshot::text as s
    from public.reports r
   where r.snapshot is not null
     and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
), classified as (
  select o.*,
         exists (select 1 from public.dm_messages m where m.media_url = o.name or m.voice_url = o.name) as referenced,
         exists (select 1 from held_reports h where strpos(h.s, o.name) > 0) as held,
         exists (select 1 from public.dm_conversations c where c.id::text = o.conv) as conv_alive
    from objs o
)
select case
         when held and not referenced then 'retenido_por_reporte (no es huérfano)'
         when not conv_alive then 'conversacion_borrada'
         else 'conversacion_viva'
       end as categoria,
       count(*) as objetos,
       coalesce(sum(bytes), 0) as bytes,
       min(created_at) as mas_antiguo,
       max(created_at) as mas_nuevo
  from classified
 where not referenced
 group by 1
 order by 1;

-- (Opcional, para revisar a mano: el mismo criterio, solo los 20 más antiguos de «conversacion_borrada»; no hay datos de personas, solo rutas con ids.)
-- with ... (copiar el bloque de arriba) select name, created_at from classified where not referenced and not held and not conv_alive order by created_at limit 20;

-- ───────── Otros buckets relacionados (también solo lectura) ─────────
-- match-photos: deleteMatchPhoto (app) borra la fila y DESPUÉS el objeto, ignorando un fallo del borrado del objeto; si ese segundo paso falla, el archivo se queda
-- sin fila. (Las fotos rechazadas por moderación automática ya las borra la función moderate-match-photo; su fila queda.) Cuenta los objetos sin fila de más de 1 hora:
select count(*) as match_photos_sin_fila, coalesce(sum((o.metadata ->> 'size')::bigint), 0) as bytes
  from storage.objects o
 where o.bucket_id = 'match-photos'
   and o.created_at < now() - interval '1 hour'
   and not exists (select 1 from public.match_photos p where p.path = o.name);
-- voice-notes y post-media del chat de salas: ya existe public.chat_media_backlog_preview() (migración 278, solo cuenta).
-- Archivos cuyo dueño ya no existe (carpeta de una persona borrada): supabase/scripts/storage_orphans_cleanup.mjs (por defecto solo lista).
