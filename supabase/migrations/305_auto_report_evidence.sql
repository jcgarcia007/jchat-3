-- JChat 3.0 — E6f (2026-12-15): la evidencia de un reporte AUTOMÁTICO de foto de DM no se pierde al eliminar la cuenta.
-- Reversión: supabase/rollbacks/305_auto_report_evidence_rollback.sql · Comprobación: supabase/scripts/305_check.sql · Pruebas: supabase/scripts/test_305_local.sh y test_305_e2e_local.mjs
-- Idempotente y no destructiva (solo CREATE OR REPLACE de cuatro funciones; ningún dato ni esquema cambia).
--
-- Problema: dm_photo_set_verdict (279) crea el reporte automático «sexual_content» con un snapshot SIN la ruta del archivo (solo conversation_id y la marca 'media').
-- user_held_evidence (272) saca los archivos a conservar de snapshot->>'media_url', así que delete-account (3a copia → 3b purga) no copiaba la foto y la perdía
-- al eliminar la cuenta de quien la subió (hallazgo §2.6 del informe E6e).
--
-- Qué hace (cada función parte de su definición vigente; md5 de partida en el informe):
--   A. dm_photo_set_verdict (vigente: 279): el reporte de SafeSearch guarda además 'media_url' = la ruta exacta (la misma clave que usan los reportes de usuario);
--      así user_held_evidence, chat_media_paths_in_use y retention_purge lo tratan igual. (El reporte «invalid_media_source» no: su origen no está en dm-media.)
--   B. user_held_evidence (vigente: 272): red de seguridad para los reportes automáticos YA existentes (sin ruta): copia también los archivos de dm-media de la persona
--      reportada en esa conversación (un reporte por conversación). Se reconoce por la marca 'media' del snapshot y la ausencia de media_url/voice_url.
--   C. chat_media_paths_in_use (vigente: 304): la retención de TODA la carpeta de una conversación se limita a esos reportes antiguos sin ruta (antes: cualquier
--      reporte dm_message en hold sin ruta, incluido uno de un mensaje de solo texto). Los nuevos retienen solo su archivo.
--   D. retention_purge (vigente: 272): al caducar la retención, además de encolar las copias de report-evidence, encola en chat_media_purge_queue el ORIGINAL de dm-media
--      si sigue en el bucket (hallazgo 2 de E6e: nada lo volvía a encolar). chat-media-purge comprueba antes que no esté en uso.
--
-- El snapshot de los reportes existentes NO se modifica. Despliegue: no hay función que desplegar (delete-account y chat-media-purge no cambian): solo aplicar esta migración.

-- ───────── A. dm_photo_set_verdict ─────────
create or replace function public.dm_photo_set_verdict(p_message_id uuid, p_status text, p_scores jsonb default null)
returns void
language plpgsql
security definer
set search_path = 'public'
as $$
declare v_sender uuid; v_conv uuid; v_created timestamptz; v_media text;
begin
  if p_status not in ('clear', 'blurred', 'rejected') then raise exception 'invalid_status' using errcode = '22023'; end if;
  update public.dm_messages
     set media_moderation = p_status, media_moderated_at = now(), media_moderation_scores = p_scores
   where id = p_message_id and media_moderation = 'pending'
   returning sender_id, conversation_id, created_at, media_url into v_sender, v_conv, v_created, v_media;
  if not found then return; end if;

  if p_status = 'rejected' and p_scores is null then
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    values (null, v_sender, 'dm_message', p_message_id, 'other',
            'Automatic report: a direct-message image whose source is not the private dm-media bucket was blocked (not an image-content detection).',
            jsonb_build_object('conversation_id', v_conv, 'created_at', v_created, 'cause', 'invalid_media_source'),
            'normal', 'pending');
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (null, 'dm_photo_rejected', 'dm_message', p_message_id, 'invalid media source (not dm-media)');
  elsif p_status = 'rejected' then
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    values (null, v_sender, 'dm_message', p_message_id, 'sexual_content',
            'Automatic report: explicit photo detected in a direct message.',
            jsonb_build_object('conversation_id', v_conv, 'created_at', v_created, 'media_url', v_media,
                               'media', 'dm-media (private bucket; no public URL is stored here)', 'scores', p_scores),
            'urgent', 'pending');
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (null, 'dm_photo_rejected', 'dm_message', p_message_id, 'SafeSearch: explicit adult content');
  end if;
end;
$$;

-- ───────── B. user_held_evidence ─────────
create or replace function public.user_held_evidence(p_user uuid)
returns table (report_id uuid, content_type text, src_bucket text, src_path text)
language sql stable security definer set search_path = public, storage
as $$
  with held as (
    select r.id, r.content_type, r.snapshot, r.evidence
    from public.reports r
    where r.reported_user_id = p_user
      and r.snapshot is not null
      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
  ), refs as (
    select h.id, h.content_type, h.evidence, f.val
    from held h
    cross join lateral (
      select h.snapshot ->> 'media_url' as val
      union all select h.snapshot ->> 'voice_url'
      union all select h.snapshot ->> 'avatar_url'
      union all select e from jsonb_array_elements_text(
        case when jsonb_typeof(h.snapshot -> 'media_urls') = 'array' then h.snapshot -> 'media_urls' else '[]'::jsonb end) e
    ) f
    where f.val is not null and f.val <> ''
  ), parsed as (
    select refs.*, regexp_match(refs.val, '^https?://[^/]+/storage/v1/object/(?:public|sign|authenticated)/([^/?#]+)/([^?#]+)') as m
    from refs
  ), resolved as (
    select p.id, p.content_type, p.evidence,
           case when p.m is not null then p.m[1]
                when p.content_type = 'user' then 'avatars'
                when p.content_type = 'post' then 'profile-media'
                when p.content_type = 'story' then 'story-media'
                when p.content_type = 'dm_message' then 'dm-media'
                when p.content_type = 'message' then case when p.val like 'room/%' then 'voice-notes' else 'post-media' end
           end as b,
           case when p.m is not null then p.m[2] else p.val end as pth
    from parsed p
  )
  , direct as (
    select x.id, x.content_type, x.b, x.pth
    from resolved x
    where x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media', 'dm-media', 'voice-notes')
      and exists (select 1 from storage.objects o where o.bucket_id = x.b and o.name = x.pth)
      and exists (select 1 from public.storage_user_object_paths(p_user) s where s.bucket_id = x.b and s.name = x.pth)
      and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth)
  ),
  -- Red de seguridad (305): un reporte AUTOMÁTICO de foto de DM anterior a la 305 no lleva la ruta (solo conversation_id y la marca 'media'):
  -- se copian todos los archivos de dm-media de esa persona en esa conversación (conservador). Cada reporte en hold lleva su propia copia (el destino lleva el id del reporte).
  legacy as (
    select l.id, l.content_type, l.conv, l.evidence
    from (
      select r.id, r.content_type, r.evidence, r.created_at, r.snapshot ->> 'conversation_id' as conv
      from public.reports r
      where r.reported_user_id = p_user
        and r.content_type = 'dm_message'
        and r.snapshot is not null
        and (r.snapshot -> 'media') is not null
        and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url', '') = ''
        and (r.snapshot ->> 'conversation_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
    ) l
  ), net as (
    select l.id, l.content_type, 'dm-media'::text as b, s.name as pth
    from legacy l
    join public.storage_user_object_paths(p_user) s on s.bucket_id = 'dm-media' and split_part(s.name, '/', 1) = lower(l.conv)
    where not exists (select 1 from jsonb_array_elements(l.evidence) ev where ev ->> 'src_bucket' = 'dm-media' and ev ->> 'src_path' = s.name)
  )
  select distinct u.id, u.content_type, u.b, u.pth
  from (select * from direct union all select * from net) u
  order by 1, 3, 4;
$$;

revoke all on function public.user_held_evidence(uuid) from public, anon, authenticated;
grant execute on function public.user_held_evidence(uuid) to service_role;

-- ───────── C. chat_media_paths_in_use ─────────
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
                      and (r.snapshot -> 'media') is not null  -- reporte automático anterior a la 305 (solo conversation_id)
                      and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url') is null  -- con ruta (usuario o 305) retiene solo su archivo
                      and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at))
  ) u
  where u.p = any (p_paths);
$$;
revoke all on function public.chat_media_paths_in_use(text, text[]) from public, anon, authenticated;
grant execute on function public.chat_media_paths_in_use(text, text[]) to service_role;

-- ───────── D. retention_purge ─────────
create or replace function public.retention_purge() returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v jsonb := '{}'::jsonb;
  n integer;
  v_report_ids uuid[];
begin
  -- cola de correos: enviados 30 días; fallidos u omitidos 90 días (pending nunca)
  with d as (
    delete from public.outbound_emails where id in (
      select id from public.outbound_emails
       where (status = 'sent' and sent_at < now() - interval '30 days')
          or (status in ('failed', 'skipped') and created_at < now() - interval '90 days')
       limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('outbound_emails', n); end if;

  -- moderación de fotos: 90 días desde la última fecha que tenga la fila (sin ninguna fecha, no se toca)
  with d as (
    delete from public.photo_moderation_log where (kind, ref_id) in (
      select kind, ref_id from public.photo_moderation_log
       where greatest(last_attempt_at, alerted_at, notified_at) < now() - interval '90 days'
       limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('photo_moderation_log', n); end if;

  with d as (
    delete from public.review_bypass_log where id in (
      select id from public.review_bypass_log where at < now() - interval '90 days' limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('review_bypass_log', n); end if;

  -- registros de seguridad: 90 días; 365 días el historial de moderación y del propio borrado
  with d as (
    delete from public.security_logs where id in (
      select id from public.security_logs
       where created_at < now() - case
         when action like 'report\_%' or action in ('user_suspended', 'user_unsuspended', 'retention_purge', 'email_unbanned') then interval '365 days'
         else interval '90 days' end
       limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('security_logs', n); end if;

  with d as (
    delete from public.moderation_logs where id in (
      select id from public.moderation_logs where created_at < now() - interval '365 days' limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('moderation_logs', n); end if;

  with d as (
    delete from public.tod_moderation_log where id in (
      select id from public.tod_moderation_log where created_at < now() - interval '365 days' limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('tod_moderation_log', n); end if;

  with d as (
    delete from public.table_reservation_log where id in (
      select id from public.table_reservation_log where created_at < now() - interval '365 days' limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('table_reservation_log', n); end if;

  -- reportes cerrados: 1 año desde la resolución; seguridad infantil o escalados a NCMEC: 2 años; los pendientes no se borran nunca.
  -- Sus copias de evidencia (bucket report-evidence) se encolan antes: la edge function evidence-purge las borra de Storage.
  select coalesce(array_agg(id), '{}') into v_report_ids from (
    select id from public.reports
     where status in ('dismissed', 'resolved')
       and resolved_at is not null
       and resolved_at < now() - case
         when lower(split_part(coalesce(reason, ''), ':', 1)) in ('child_safety', 'minor', 'sexual_content') or resolution = 'escalated_ncmec'
           then interval '730 days'
         else interval '365 days' end
     limit 5000
  ) s;
  -- Originales en dm-media (305): si la foto del reporte que caduca sigue en el bucket (p. ej. la otra persona eliminó la cuenta y la 304 la dejó retenida),
  -- se encola para borrarse; chat-media-purge comprueba antes que ningún mensaje vivo ni otro reporte en hold la use.
  if cardinality(v_report_ids) > 0 then
    begin
    insert into public.chat_media_purge_queue (bucket, path)
      select 'dm-media', o.name from public.reports r join storage.objects o on o.bucket_id = 'dm-media' and o.name = r.snapshot ->> 'media_url'
       where r.id = any (v_report_ids) and r.content_type = 'dm_message'
      union
      select 'dm-media', o.name from public.reports r join storage.objects o on o.bucket_id = 'dm-media' and o.name = r.snapshot ->> 'voice_url'
       where r.id = any (v_report_ids) and r.content_type = 'dm_message'
      union
      select 'dm-media', o.name from public.reports r
        join storage.objects o on o.bucket_id = 'dm-media'
         and o.name collate "C" >= (r.snapshot ->> 'conversation_id') || '/' and o.name collate "C" < (r.snapshot ->> 'conversation_id') || '0'
       where r.id = any (v_report_ids) and r.content_type = 'dm_message'
         and (r.snapshot -> 'media') is not null
         and coalesce(r.snapshot ->> 'media_url', r.snapshot ->> 'voice_url', '') = ''
         and (r.snapshot ->> 'conversation_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
         and not exists (select 1 from public.dm_conversations c where c.id::text = lower(r.snapshot ->> 'conversation_id'))
      on conflict (bucket, path) do nothing;
    exception when others then
      raise warning 'retention_purge: could not queue dm-media originals (sqlstate %)', sqlstate;
    end;
  end if;
  insert into public.evidence_purge_queue (bucket, path)
    select distinct e ->> 'bucket', e ->> 'path'
      from public.reports r, jsonb_array_elements(r.evidence) e
     where r.id = any (v_report_ids) and e ->> 'bucket' is not null and e ->> 'path' is not null
    on conflict (bucket, path) do nothing;
  with d as (
    delete from public.reports where id = any (v_report_ids) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('reports', n); end if;

  with d as (
    delete from public.banned_emails where fingerprint in (
      select fingerprint from public.banned_emails where expires_at < now() limit 5000) returning 1
  ) select count(*) into n from d;
  if n > 0 then v := v || jsonb_build_object('banned_emails', n); end if;

  if v <> '{}'::jsonb then
    insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    values (null, 'retention_purge', 'retention', null, v::text);
  end if;
  return v;
end;
$$;

revoke all on function public.retention_purge() from public, anon, authenticated;
grant execute on function public.retention_purge() to service_role;
