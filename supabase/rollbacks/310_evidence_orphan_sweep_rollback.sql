-- Rollback de la 310: quita el cron, la función del barrido y su tabla (solo estado de comprobaciones, se reconstruye sola) y deja
-- evidence_copy_done como la 309 (md5 1da68124331e5da1178578108b00efa3) y la liberación como la 307. Antes hay que revertir la 312. Repetible.
do $guard$
begin
  -- quitar esta migración deja evidence_copy_done y la liberación SIN la protección de los archivos ajenos: no se hace mientras pueda importar
  if exists (select 1 from pg_trigger where tgname = 'trg_publish_media_source_guard') then
    raise exception 'revierte antes la 312';
  end if;
  if to_regprocedure('private.may_delete_original(uuid,text,text)') is null then return; end if;  -- ya revertida
  if (
       exists (select 1 from public.evidence_copy_queue q join public.reports r on r.id = q.report_id where not private.may_delete_original(r.reported_user_id, q.bucket, q.path))
    or exists (select 1 from public.reports r cross join lateral jsonb_array_elements(r.evidence) e
                where coalesce(r.resolution, 'adult_nudity') = 'adult_nudity' and not private.may_delete_original(r.reported_user_id, e ->> 'src_bucket', e ->> 'src_path'))) then
    raise exception 'hay reportes con archivos de otra cuenta: revertir permitiría borrarlos';
  end if;
end
$guard$;
select cron.unschedule(jobid) from cron.job where jobname = 'evidence-orphan-sweep';
create or replace function public.evidence_copy_done(p_queue_id uuid, p_entry jsonb default null) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare q record; r record; v_gone boolean;
  s record; v_used boolean; v_deadline timestamptz; v_failed text; v_file uuid;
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
  -- 309: el recorrido «¿alguien más usa este archivo?» va en su propio bloque y con tope de 3 s. Si no termina, la anotación de arriba se conserva
  -- y el original NO se borra. Las comprobaciones son las de la 307, una dirección cada vez para poder mirar el reloj (statement_timeout no se
  -- puede rearmar a mitad de una llamada).
  begin
    v_used := exists (select 1 from public.dm_messages m where m.media_url = q.path or m.voice_url = q.path);
    if not v_used then
      v_deadline := clock_timestamp() + interval '3 seconds';
      for s in
        select m.media_url as url from public.messages m where m.media_url is not null
        union all select x from public.posts p, unnest(p.media_urls) x
        union all select t.media_url from public.stories t where t.media_url is not null
        union all select w.avatar_url from public.users w where w.avatar_url is not null
      loop
        if clock_timestamp() > v_deadline then raise exception using errcode = 'query_canceled'; end if;
        v_used := coalesce(strpos(s.url || ' ' || coalesce(private.storage_url_text(s.url), ''), q.path) > 0, false);
        exit when v_used;
      end loop;
    end if;
  -- query_canceled (tope propio o statement_timeout del rol) no entra en OTHERS. Cualquier otro fallo de este bloque, que solo lee, se trata igual:
  -- conservar el original es el lado seguro, y queda registrado con su código.
  exception when query_canceled or others then
    v_failed := sqlstate;
  end;
  if v_failed is not null then
    -- un registro por archivo (md5 de bucket/ruta: sin datos personales); la serie por archivo del candado de arriba evita duplicados
    v_file := md5(q.bucket || '/' || q.path)::uuid;
    begin
      insert into public.security_logs (actor_id, action, target_type, target_id, detail)
        select null, 'evidence_orphan_check_unfinished', 'evidence_original', v_file, q.bucket || ' ' || v_failed
         where not exists (select 1 from public.security_logs l where l.action = 'evidence_orphan_check_unfinished' and l.target_id = v_file);
    exception when query_canceled or others then
      raise warning 'evidence_copy_done: could not log the unfinished check (sqlstate %)', sqlstate;
    end;
    -- dm-media es privado y chat-media-purge comprueba sus usos exactos (mensajes, reportes en hold, copias pendientes): que lo decida él.
    -- En los demás buckets su comprobación no mira historias ni avatares: el original se queda.
    if q.bucket = 'dm-media' then
      begin
        insert into public.chat_media_purge_queue (bucket, path) values (q.bucket, q.path) on conflict (bucket, path) do nothing;
      exception when query_canceled or others then
        raise warning 'evidence_copy_done: could not queue the original (sqlstate %)', sqlstate;
      end;
    end if;
    return false;
  end if;
  if v_used then return false; end if;
  if q.bucket in ('dm-media', 'voice-notes') or (q.bucket = 'post-media' and q.path ~ '^[^/]+/[^/]+$') then
    begin  -- 309: esta fila es solo una red; si falla no debe deshacer la anotación
      insert into public.chat_media_purge_queue (bucket, path) values (q.bucket, q.path) on conflict (bucket, path) do nothing;  -- por si el borrado directo falla
    exception when query_canceled or others then
      raise warning 'evidence_copy_done: could not queue the original (sqlstate %)', sqlstate;
    end;
  end if;
  return true;
end;
$$;
revoke all on function public.evidence_copy_done(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.evidence_copy_done(uuid, jsonb) to service_role;
drop function if exists public.evidence_orphan_sweep();
drop table if exists private.orphan_file_checks;

CREATE OR REPLACE FUNCTION public.evidence_release_adult_nudity()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

drop function if exists private.may_delete_original(uuid, text, text);
