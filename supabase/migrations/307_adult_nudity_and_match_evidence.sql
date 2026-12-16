-- JChat 3.0 — E6h (2026-12-15): resolución «desnudo adulto, sin infracción» (copia borrada a los 7 días), rechazo manual de fotos de Match con evidencia
-- y fotos en los reportes de persona de Match. SE APLICA JUSTO DESPUÉS DE LA 306.
-- Reversión: supabase/rollbacks/307_adult_nudity_and_match_evidence_rollback.sql · Comprobación: supabase/scripts/307_check.sql
-- Idempotente; no borra nada al aplicarse ni cambia columnas. Desplegar ANTES las funciones (incluida chat-media-purge, que pasa a admitir match-photos).

-- ───────── A. La regla de retención (vigente: 272; la usan el chat del local, los DM, la copia y delete-account) ─────────
create or replace function public.report_in_hold(p_status text, p_reason text, p_resolution text, p_resolved_at timestamptz, p_created_at timestamptz)
returns boolean
language sql stable set search_path to 'public'
as $$
  select p_status = 'pending'
      or ((lower(split_part(coalesce(p_reason, ''), ':', 1)) in ('child_safety', 'minor', 'sexual_content', 'explicit') or p_resolution = 'escalated_ncmec')
          -- 307: «desnudo adulto, sin infracción» sale del hold. Solo para contenido sexual: child_safety y minor no salen nunca.
          and not (p_resolution is not distinct from 'adult_nudity' and lower(split_part(coalesce(p_reason, ''), ':', 1)) not in ('child_safety', 'minor'))
          and coalesce(p_resolved_at, p_created_at) > now() - interval '365 days');
$$;

-- admin_resolve_report (vigente: 245) admite la resolución nueva
CREATE OR REPLACE FUNCTION "public"."admin_resolve_report"("p_report_id" "uuid", "p_resolution" "text", "p_note" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare v_uid uuid := auth.uid();
begin
  if not public.is_platform_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_resolution not in ('dismissed','no_action','content_removed','user_suspended','escalated_ncmec','adult_nudity') then
    raise exception 'invalid_resolution' using errcode = '22023';
  end if;
  update public.reports
     set status = case when p_resolution = 'dismissed' then 'dismissed' else 'resolved' end,
         resolution = p_resolution, admin_note = nullif(left(trim(coalesce(p_note, '')), 2000), ''),
         resolved_at = now(), resolved_by = v_uid
   where id = p_report_id;
  if not found then raise exception 'not_found' using errcode = 'P0002'; end if;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
  values (v_uid, 'report_resolved', 'report', p_report_id, p_resolution);
end;
$$;

-- ───────── B. Quién puede usar «adult_nudity» (trigger: cubre la RPC y el UPDATE directo que permite la política «admin update reports») ─────────
create or replace function public.reports_adult_nudity_guard() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if lower(split_part(coalesce(new.reason, ''), ':', 1)) not in ('sexual_content', 'explicit')
     or new.status <> 'resolved' or new.resolved_at is null
     or (tg_op = 'UPDATE' and old.resolution is not distinct from 'escalated_ncmec')
     or exists (select 1 from public.security_logs l where l.action = 'report_resolved' and l.target_id = new.id and l.detail = 'escalated_ncmec') then
    raise exception 'adult_nudity_not_allowed' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function public.reports_adult_nudity_guard() from public, anon, authenticated;
create or replace trigger trg_reports_resolution_guard before insert or update on public.reports
  for each row when (new.resolution = 'adult_nudity') execute function public.reports_adult_nudity_guard();

-- ───────── C. A los 7 días: borrar la copia (y cualquier original que ya no sea contenido de nadie); el registro del reporte se queda ─────────
create or replace function public.evidence_release_adult_nudity() returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_ids uuid[]; v_files jsonb;
begin
  select coalesce(array_agg(s.id), '{}') into v_ids from (
    select r.id from public.reports r
     where r.resolution = 'adult_nudity' and r.status = 'resolved' and r.resolved_at <= now() - interval '7 days'
       and (r.evidence <> '[]'::jsonb or exists (select 1 from public.evidence_copy_queue q where q.report_id = r.id))
     order by r.resolved_at limit 500
     for update of r
  ) s;
  if cardinality(v_ids) = 0 then return 0; end if;

  select coalesce(jsonb_agg(f), '[]'::jsonb) into v_files from (
    select e ->> 'bucket' as copy_bucket, e ->> 'path' as copy_path, e ->> 'src_bucket' as b, e ->> 'src_path' as p
      from public.reports r, jsonb_array_elements(r.evidence) e where r.id = any (v_ids)
    union all
    select 'report-evidence', q.report_id || '/' || q.bucket || '/' || q.path, q.bucket, q.path   -- copia aún pendiente: se cancela
      from public.evidence_copy_queue q where q.report_id = any (v_ids)
  ) f;

  insert into public.evidence_purge_queue (bucket, path)
    select distinct x.copy_bucket, x.copy_path from jsonb_to_recordset(v_files) as x(copy_bucket text, copy_path text)
     where x.copy_bucket is not null and x.copy_path is not null
    on conflict (bucket, path) do nothing;
  delete from public.evidence_copy_queue where report_id = any (v_ids);
  update public.reports set evidence = '[]'::jsonb, evidence_copied_at = null where id = any (v_ids);
  -- originales: chat-media-purge comprueba antes que nadie los use (mensaje o DM vivo, foto de Match no rechazada, otro reporte)
  insert into public.chat_media_purge_queue (bucket, path)
    select distinct o.bucket_id, o.name from jsonb_to_recordset(v_files) as x(b text, p text)
      join storage.objects o on o.bucket_id = x.b and o.name = x.p
     where x.b in ('post-media', 'voice-notes', 'dm-media', 'match-photos')
    on conflict (bucket, path) do nothing;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    select null, 'report_evidence_released', 'report', i, 'adult_nudity' from unnest(v_ids) i;
  return cardinality(v_ids);
end;
$$;
revoke all on function public.evidence_release_adult_nudity() from public, anon, authenticated;
grant execute on function public.evidence_release_adult_nudity() to service_role;
do $$ begin
  if not exists (select 1 from cron.job where jobname = 'evidence-release-adult-nudity') then
    perform cron.schedule('evidence-release-adult-nudity', '17 * * * *', 'select public.evidence_release_adult_nudity()');
  end if;
end $$;

-- ───────── D. retention_purge (vigente: 305): con adult_nudity el registro dura 1 año ─────────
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
         when lower(split_part(coalesce(reason, ''), ':', 1)) in ('child_safety', 'minor') or resolution = 'escalated_ncmec'
              or (lower(split_part(coalesce(reason, ''), ':', 1)) in ('sexual_content', 'explicit') and resolution is distinct from 'adult_nudity')  -- 307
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

-- ───────── E. Rechazo del moderador «explícita» / «posible menor»: el mismo reporte que el automático (vigente: 306) ─────────
create or replace function public.match_photo_auto_report() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  -- Sin «exception»: si el reporte no se puede crear, el rechazo se revierte, la foto sigue pendiente (no la ve nadie) y el cron de moderación reintenta.
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    select null, new.user_id, 'match_photo', new.id,
           case when new.rejection_reason = 'admin_minor' then 'child_safety' else 'sexual_content' end,
           case new.rejection_reason
             when 'admin_minor' then 'Moderator rejection: possible minor in a Match profile photo.'
             when 'admin_explicit' then 'Moderator rejection: explicit photo in a Match profile.'
             else 'Automatic report: explicit photo rejected from a Match profile.' end,
           jsonb_build_object('media_url', new.path, 'created_at', new.created_at, 'cause', new.rejection_reason, 'scores', new.moderation),
           'urgent', 'pending'
     where not exists (select 1 from public.reports r where r.content_type = 'match_photo' and r.content_id = new.id and r.snapshot ->> 'media_url' = new.path
                        and r.reason = case when new.rejection_reason = 'admin_minor' then 'child_safety' else 'sexual_content' end);
  return null;
end;
$$;
create or replace trigger trg_match_photo_auto_report after update of status, rejection_reason on public.match_photos
  for each row when (new.status = 'rejected' and new.rejection_reason in ('auto_explicit', 'admin_explicit', 'admin_minor')
                     and (old.status is distinct from new.status or old.rejection_reason is distinct from new.rejection_reason))
  execute function public.match_photo_auto_report();

-- ───────── F. Reportes de persona en Match (match_report vigente: 282; selección y limpieza vigentes: 306) ─────────
create or replace function public.match_report(p_business_id uuid, p_reported_user_id uuid, p_reason text, p_details text default null)
returns uuid
language plpgsql security definer set search_path to 'public'
as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_owner uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_reason is null or p_reason not in ('harassment','explicit','minor','scam','other') then raise exception 'invalid_reason' using errcode = '22023'; end if;
  if p_reported_user_id is null or p_reported_user_id = v_uid then raise exception 'invalid_target' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('reports:' || v_uid::text, 0));

  -- One open report per reporter -> reported and reason; 'minor' (urgent) also at most once per 24 h, whatever its status.
  -- A repeat answers with the existing id: no new row, no alert, no notification.
  select r.id into v_id from public.reports r
   where r.reporter_id = v_uid and r.reported_user_id = p_reported_user_id and r.content_type = 'match'
     and split_part(r.reason, ':', 1) = p_reason
     and (r.status = 'pending' or (p_reason = 'minor' and r.created_at > now() - interval '24 hours'))
   order by r.created_at desc limit 1;
  if v_id is not null then return v_id; end if;

  -- A real Match relation at THIS venue (what match_get_profile / match_get_activity let the person see), or an ephemeral Match chat,
  -- or both having been in this venue's Match in the last 24 h (so a report right after leaving is not lost).
  if not (
       public.match_common_business(v_uid, p_reported_user_id) is not distinct from p_business_id and p_business_id is not null
    or exists (select 1 from public.matches m where m.business_id = p_business_id
                and m.user_a = least(v_uid, p_reported_user_id) and m.user_b = greatest(v_uid, p_reported_user_id))
    or exists (select 1 from public.match_swipes s where s.business_id = p_business_id
                and ((s.swiper_id = v_uid and s.target_id = p_reported_user_id)
                  or (s.swiper_id = p_reported_user_id and s.target_id = v_uid and s.action in ('like','super') and s.undone_at is null)))
    or exists (select 1 from public.dm_conversations c where c.ephemeral_business_id = p_business_id
                and c.user_a = least(v_uid, p_reported_user_id) and c.user_b = greatest(v_uid, p_reported_user_id))
    or exists (select 1 from public.match_presence v
                 join public.match_presence t on t.business_id = v.business_id and t.user_id = p_reported_user_id
                where v.user_id = v_uid and v.business_id = p_business_id
                  and v.active_since is not null and v.last_seen_at > now() - interval '24 hours'
                  and t.active_since is not null and t.last_seen_at > now() - interval '24 hours')
  ) then
    raise exception 'invalid_target' using errcode = '22023';
  end if;

  if (select count(*) from public.reports r where r.reporter_id = v_uid and r.created_at > now() - interval '24 hours') >= 20 then
    raise exception 'report_limit' using errcode = '42501';
  end if;

  insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, status, business_id, snapshot)
  values (v_uid, p_reported_user_id, 'match', null, p_reason || coalesce(': ' || left(p_details, 500), ''), 'pending', p_business_id,
    -- 307: cuando la foto es la evidencia (explícita / menor), las rutas de las fotos APROBADAS de la persona reportada en este momento
    case when p_reason in ('explicit', 'minor') then
      (select jsonb_build_object('media_urls', jsonb_agg(p.path order by p.sort, p.created_at))
         from public.match_photos p where p.user_id = p_reported_user_id and p.status = 'approved' having count(*) > 0)
    end)
  returning id into v_id;
  -- doble destino: cola del superadmin (ya lee reports) + aviso al dueño del local
  select owner_id into v_owner from public.businesses where id = p_business_id;
  if v_owner is not null and v_owner <> v_uid then
    insert into public.notifications (user_id, type, payload)
    values (v_owner, 'work_alert', jsonb_build_object('kind','match_report','business_id', p_business_id, 'report_id', v_id, 'reason', p_reason, 'reported_user_id', p_reported_user_id));
  end if;
  return v_id;
end;
$$;

create or replace function private.storage_url_text(p_raw text) returns text
language plpgsql immutable set search_path = ''
as $$
declare v text; seg text; dec text; part text; acc text[] := '{}'; top integer := 0;
begin
  if p_raw is null then return null; end if;
  -- la escribe el cliente y esto corre dentro del alta del reporte: tamaño acotado y coste lineal (sin concatenar en bucle)
  -- como el navegador: recorta espacios y controles de los extremos, quita TAB/CR/LF, «\» vale «/», fuera consulta y fragmento
  v := btrim(p_raw, E'\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f ');
  v := translate(v, E'\t\n\r', '');
  v := split_part(split_part(v, '?', 1), '#', 1);  -- no llegan al servidor: fuera antes del tope
  if length(v) > 200000 then return p_raw; end if;  -- después de quitar el relleno que el navegador ignora
  v := replace(v, chr(92), '/');
  foreach seg in array string_to_array(v, '/') loop
    dec := seg;
    if position('%' in seg) > 0 then
      begin  -- cada segmento por separado: un byte inválido no impide decodificar el resto
        select convert_from(string_agg(case when t.m[1] ~ '^%[0-9a-fA-F]{2}$' then decode(substr(t.m[1], 2), 'hex') else convert_to(t.m[1], 'UTF8') end, ''::bytea order by t.n), 'UTF8')
          into dec from regexp_matches(seg, '%[0-9a-fA-F]{2}|[^%]+|%', 'g') with ordinality as t(m, n);
      exception when others then dec := seg;
      end;
    end if;
    foreach part in array string_to_array(dec, '/') loop
      if part = '' or part = '.' then continue;
      elsif part = '..' then top := greatest(top - 1, 0);  -- puntero: recortar el array en cada «..» era cuadrático
      else top := top + 1; acc[top] := part;
      end if;
    end loop;
  end loop;
  return array_to_string(acc[1:top], '/');
end;
$$;
create or replace function public.report_evidence_files(p_report uuid)
returns table (bucket text, path text)
language sql stable security definer set search_path = public, storage
as $$
  with r as (
    select * from public.reports x
    where x.id = p_report and x.reported_user_id is not null and x.snapshot is not null
      and public.report_in_hold(x.status, x.reason, x.resolution, x.resolved_at, x.created_at)
  ), refs as (
    select r.content_type, r.evidence, r.reported_user_id::text as uid, f.val
    from r
    cross join lateral (
      select r.snapshot ->> 'media_url' as val
      union all select r.snapshot ->> 'voice_url'
      union all select r.snapshot ->> 'avatar_url'
      union all select e from jsonb_array_elements_text(
        case when jsonb_typeof(r.snapshot -> 'media_urls') = 'array' then r.snapshot -> 'media_urls' else '[]'::jsonb end) e
    ) f
    where f.val is not null and f.val <> ''
  ), sized as (
    select refs.*, sum(length(split_part(split_part(refs.val, '?', 1), '#', 1))) over (order by length(split_part(split_part(refs.val, '?', 1), '#', 1)), refs.val rows unbounded preceding) as used
    from refs
  ), parsed as (
    select sized.content_type, sized.evidence, sized.uid, sized.val,
           regexp_match(case when sized.used <= 1000000 then private.storage_url_text(sized.val) else sized.val end, 'storage/v1/(?:object|render/image)/(?:public|sign|authenticated)/([^/]+)/(.+)$', 'i') as m
    from sized
  ), resolved as (
    select p.content_type, p.evidence, p.uid,
           case when p.m is not null then p.m[1]
                when p.content_type = 'user' then 'avatars'
                when p.content_type = 'post' then 'profile-media'
                when p.content_type = 'story' then 'story-media'
                when p.content_type = 'dm_message' then 'dm-media'
                when p.content_type in ('match_photo', 'match') then 'match-photos'
                when p.content_type = 'message' then case when p.val like 'room/%' then 'voice-notes' else 'post-media' end
           end as b,
           case when p.m is not null then p.m[2] else p.val end as pth
    from parsed p
    union all
    select p.content_type, p.evidence, p.uid, lit.m[1], lit.m[2]
    from parsed p
    cross join lateral (select regexp_match(p.val, '^https?://[^/]+/storage/v1/object/(?:public|sign|authenticated)/([^/?#]+)/([^?#]+)') as m) lit
    where lit.m is not null
  )
  select distinct x.b, x.pth
  from resolved x
  where (x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media', 'dm-media', 'voice-notes')
         or (x.b = 'match-photos' and x.content_type in ('match_photo', 'match')))
    and exists (select 1 from storage.objects o where o.bucket_id = x.b and o.name = x.pth)
    and case x.b  -- el archivo es de la persona reportada (mismas formas de ruta que storage_user_object_paths)
          when 'dm-media' then split_part(x.pth, '/', 2) = x.uid
          when 'voice-notes' then split_part(x.pth, '/', 1) = 'room' and split_part(x.pth, '/', 3) = x.uid
          else split_part(x.pth, '/', 1) = x.uid
        end
    and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth);
$$;
create or replace function public.evidence_copy_done(p_queue_id uuid, p_entry jsonb default null) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare q record; r record; v_gone boolean;
begin
  select bucket, path into q from public.evidence_copy_queue where id = p_queue_id;
  if found then perform pg_advisory_xact_lock(hashtextextended(q.bucket || '/' || q.path, 0)); end if;  -- dos reportes del mismo archivo, en serie
  delete from public.evidence_copy_queue where id = p_queue_id returning report_id, bucket, path into q;
  if not found then
    -- la fila se canceló mientras se copiaba (liberación de los 7 días): esa copia no la anota nadie, se borra
    if p_entry is not null and not exists (select 1 from public.reports x, jsonb_array_elements(x.evidence) e where e ->> 'path' = p_entry ->> 'path') then
      insert into public.evidence_purge_queue (bucket, path) values (p_entry ->> 'bucket', p_entry ->> 'path') on conflict (bucket, path) do nothing;
    end if;
    return false;
  end if;
  if p_entry is not null then
    update public.reports
       set evidence = evidence || jsonb_build_array(p_entry), evidence_copied_at = now()
     where id = q.report_id and not exists (select 1 from jsonb_array_elements(evidence) e where e ->> 'src_bucket' = p_entry ->> 'src_bucket' and e ->> 'src_path' = p_entry ->> 'src_path');
  end if;
  -- solo si de verdad quedó anotada una copia de este archivo
  select content_type, content_id, evidence into r from public.reports where id = q.report_id;
  if not found or not exists (select 1 from jsonb_array_elements(r.evidence) e where e ->> 'src_bucket' = q.bucket and e ->> 'src_path' = q.path) then return false; end if;
  if exists (select 1 from public.evidence_copy_queue o where o.bucket = q.bucket and o.path = q.path) then return false; end if;
  if q.bucket = 'match-photos' then
    if r.content_type not in ('match_photo', 'match') or exists (select 1 from public.match_photos p where p.path = q.path and p.status <> 'rejected') then return false; end if;
    insert into public.chat_media_purge_queue (bucket, path) values (q.bucket, q.path) on conflict (bucket, path) do nothing;  -- por si el borrado directo falla
    return true;
  end if;
  if q.bucket not in ('post-media', 'profile-media', 'voice-notes', 'dm-media') or r.content_id is null then return false; end if;
  v_gone := case r.content_type
    when 'post' then not exists (select 1 from public.posts x where x.id = r.content_id)
    when 'message' then not exists (select 1 from public.messages x where x.id = r.content_id)
    when 'dm_message' then not exists (select 1 from public.dm_messages x where x.id = r.content_id)
    when 'story' then not exists (select 1 from public.stories x where x.id = r.content_id)
    else false end;
  if not v_gone then return false; end if;
  if not (not exists (select 1 from public.messages m where strpos(coalesce(m.media_url, '') || ' ' || coalesce(private.storage_url_text(m.media_url), ''), q.path) > 0)
     and not exists (select 1 from public.dm_messages m where m.media_url = q.path or m.voice_url = q.path)
     and not exists (select 1 from public.posts p, unnest(p.media_urls) u where strpos(u || ' ' || private.storage_url_text(u), q.path) > 0)
     and not exists (select 1 from public.stories s where strpos(coalesce(s.media_url, '') || ' ' || coalesce(private.storage_url_text(s.media_url), ''), q.path) > 0)
     and not exists (select 1 from public.users u where strpos(coalesce(u.avatar_url, '') || ' ' || coalesce(private.storage_url_text(u.avatar_url), ''), q.path) > 0)) then return false; end if;
  if q.bucket in ('dm-media', 'voice-notes') or (q.bucket = 'post-media' and q.path ~ '^[^/]+/[^/]+$') then
    insert into public.chat_media_purge_queue (bucket, path) values (q.bucket, q.path) on conflict (bucket, path) do nothing;  -- por si el borrado directo falla
  end if;
  return true;
end;
$$;

-- ───────── G. chat_media_paths_in_use (vigente: 306) ─────────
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
                      and strpos(r.snapshot::text, p) > 0
                      and not exists (select 1 from jsonb_array_elements(r.evidence) e where e ->> 'src_path' = p))  -- 306: ya copiado, el original se libera
    union all
    -- 307: una foto de Match viva (no rechazada) nunca se borra
    select m.path from public.match_photos m where p_bucket = 'match-photos' and m.path = any (p_paths) and m.status <> 'rejected'
    union all
    -- 306: pendiente de copiar a report-evidence: no se borra hasta que la copia esté hecha
    select q.path from public.evidence_copy_queue q where q.bucket = p_bucket and q.path = any (p_paths)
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

-- ───────── H. Cierres desde el local y reportes de cliente (revisión independiente) ─────────
create or replace function public.reports_client_sanitize()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    -- 282: the venue of a report is derived by the server from the reported content (what the client sends is ignored). The two
    -- lookups run with the client's own RLS: content the reporter cannot see gives no venue.
    new.business_id := case new.content_type
      when 'message' then (select r.business_id from public.messages m join public.rooms r on r.id = m.room_id where m.id = new.content_id)
      when 'post' then (select p.business_id from public.posts p where p.id = new.content_id)
    end;
  end if;
  if current_user in ('authenticated', 'anon') and not public.is_platform_admin() then
    -- 307: los reportes de foto de Match solo los crea el servidor (uno vacío impediría guardar la evidencia)
    if new.content_type = 'match_photo' then raise exception 'invalid_content_type' using errcode = '42501'; end if;
    new.status := 'pending';
    new.priority := 'normal';            -- trg_reports_priority la sube sola (child_safety / minor → urgent; threat_violence → high)
    new.resolution := null;
    new.resolved_at := null;
    new.resolved_by := null;
    new.admin_note := null;
    new.evidence := '[]'::jsonb;
    new.evidence_copied_at := null;
    new.snapshot := null;                -- lo arma el servidor en report_content; un INSERT directo no lo necesita
    if (select count(*) from public.reports r where r.reporter_id = new.reporter_id and r.created_at > now() - interval '24 hours') >= 20 then
      raise exception 'report_limit' using errcode = '42501';
    end if;
    -- 282: a direct INSERT cannot raise a second urgent alert about the same person on the same day
    if lower(split_part(coalesce(new.reason, ''), ':', 1)) in ('child_safety', 'minor')
       and exists (select 1 from public.reports r where r.reporter_id = new.reporter_id and r.priority = 'urgent'
                    and r.reported_user_id is not distinct from new.reported_user_id and r.created_at > now() - interval '24 hours') then
      raise exception 'report_limit' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.report_platform_only(p_reason text, p_reported uuid, p_reporter uuid, p_owner uuid) returns boolean
language sql immutable set search_path = ''
as $$
  select lower(split_part(coalesce(p_reason, ''), ':', 1)) in ('child_safety', 'minor', 'sexual_content', 'explicit')  -- como report_in_hold
      or coalesce(p_reported = p_owner, false) or coalesce(p_reporter = p_owner, false);
$$;
revoke all on function public.report_platform_only(text, uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.report_platform_only(text, uuid, uuid, uuid) to service_role;
CREATE OR REPLACE FUNCTION "public"."match_resolve_report"("p_report_id" "uuid", "p_status" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_status not in ('resolved','dismissed') then raise exception 'invalid_status' using errcode = '22023'; end if;
  if not exists (select 1 from public.reports r join public.businesses b on b.id = r.business_id and b.owner_id = v_uid
                  where r.id = p_report_id and r.content_type = 'match') then raise exception 'not_owner_or_not_found' using errcode = '42501'; end if;
  -- E6i: graves, contra el dueño o creados por él, solo el equipo de JChat (admin_resolve_report)
  if exists (select 1 from public.reports r where r.id = p_report_id and public.report_platform_only(r.reason, r.reported_user_id, r.reporter_id, v_uid)) then
    raise exception 'platform_review_only' using errcode = '42501';
  end if;
  update public.reports r set
      status = case when r.status = 'pending' then p_status else r.status end,
      -- 307: con fecha (sin ella retention_purge no lo borraba nunca); un reporte ya cerrado no se toca
      resolved_at = case when r.status = 'pending' then now() else r.resolved_at end,
      resolved_by = case when r.status = 'pending' then v_uid else r.resolved_by end,
      resolution = case when r.status = 'pending' then case when p_status = 'resolved' then 'venue_owner_resolved' else 'venue_owner_dismissed' end else r.resolution end
  where r.id = p_report_id and r.content_type = 'match'
    and exists (select 1 from public.businesses b where b.id = r.business_id and b.owner_id = v_uid);
  if not found then raise exception 'not_owner_or_not_found' using errcode = '42501'; end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."tod_resolve_report"("p_report_id" "uuid", "p_status" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare v_uid uuid := auth.uid(); v_biz uuid;
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if p_status not in ('resolved','dismissed') then raise exception 'invalid_status' using errcode = '22023'; end if;
  select r.business_id into v_biz
    from public.reports r
    join public.messages m on m.id = r.content_id
   where r.id = p_report_id and r.content_type = 'message' and m.type in ('tod_round','tod_draw')
     and exists (select 1 from public.businesses b where b.id = r.business_id and b.owner_id = v_uid);
  if v_biz is null then raise exception 'not_owner_or_not_found' using errcode = '42501'; end if;
  -- E6i: graves, contra el dueño o creados por él, solo el equipo de JChat (admin_resolve_report)
  if exists (select 1 from public.reports r where r.id = p_report_id and public.report_platform_only(r.reason, r.reported_user_id, r.reporter_id, v_uid)) then
    raise exception 'platform_review_only' using errcode = '42501';
  end if;
  update public.reports
     set status = p_status, resolved_by = v_uid, resolved_at = now(),
         resolution = coalesce(resolution, case when p_status = 'resolved' then 'venue_owner_resolved' else 'venue_owner_dismissed' end)
   where id = p_report_id and status = 'pending';  -- 307: ni reabre plazos ni pisa la decisión del admin
  if not found then return; end if;
  insert into public.tod_moderation_log (business_id, actor_id, action, target_type, target_id, detail)
  values (v_biz, v_uid, 'report_' || p_status, 'report', p_report_id, '{}'::jsonb);
end $$;

CREATE OR REPLACE FUNCTION "public"."match_kick"("p_business_id" "uuid", "p_user_id" "uuid", "p_reason" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_authenticated' using errcode = '28000'; end if;
  if not exists (select 1 from public.businesses b where b.id = p_business_id and b.owner_id = v_uid) then raise exception 'not_owner' using errcode = '42501'; end if;
  insert into public.match_kicks (business_id, user_id, kicked_by, reason) values (p_business_id, p_user_id, v_uid, p_reason)
  on conflict (business_id, user_id) do update set kicked_by = excluded.kicked_by, reason = excluded.reason, created_at = now();
  update public.reports r set status = 'resolved', resolved_at = now(), resolved_by = v_uid, resolution = coalesce(r.resolution, 'venue_owner_resolved')
  where r.business_id = p_business_id and r.reported_user_id = p_user_id and r.content_type = 'match' and r.status in ('pending','reviewing')
    and not public.report_platform_only(r.reason, r.reported_user_id, r.reporter_id, v_uid);  -- E6i: lo grave sigue en la cola del equipo
  perform public.match_wipe_user_venue(p_user_id, p_business_id);
end;
$$;

-- Para el panel: qué reportes de SU local no puede cerrar el dueño. Solo ids: ningún dato nuevo.
create or replace function public.owner_platform_reports(p_business uuid) returns setof uuid
language sql stable security definer set search_path = ''
as $$
  select r.id from public.reports r
    join public.businesses b on b.id = r.business_id and b.owner_id = (select auth.uid())
   where r.business_id = p_business and public.report_platform_only(r.reason, r.reported_user_id, r.reporter_id, b.owner_id);
$$;
revoke all on function public.owner_platform_reports(uuid) from public, anon;
grant execute on function public.owner_platform_reports(uuid) to authenticated, service_role;

-- reportes que el local cerró sin fecha: el plazo empieza ahora
update public.reports set resolved_at = now() where status in ('resolved', 'dismissed') and resolved_at is null;
