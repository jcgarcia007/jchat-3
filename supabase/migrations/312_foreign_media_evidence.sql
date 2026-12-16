-- E6l · 312: un archivo de otra cuenta ya no evita la copia de evidencia.
-- Antes: subir con A, publicar con B la dirección, borrar con A: al reportar la publicación de B no se copiaba nada (report_evidence_files solo
-- aceptaba archivos de la carpeta de la persona reportada). Ahora: (1) al publicar solo se admiten archivos propios de los buckets públicos de la
-- app; (2) lo ya publicado con un archivo ajeno de un bucket público se copia igual, y nunca se borra el original de otra persona.
-- Requiere la 310. No destructiva y repetible.
set local lock_timeout = '5s';

-- ¿Puede un reporte sobre p_reported llevarse por delante este original? Sí si es suyo, o si la cuenta dueña de la carpeta ya no existe.
create or replace function private.may_delete_original(p_reported uuid, p_bucket text, p_path text) returns boolean
language sql stable security definer set search_path = ''
as $$
  select o.owner = p_reported::text
      or not exists (select 1 from public.users u where u.id::text = o.owner and u.id is distinct from p_reported)
    from (select split_part(p_path, '/', case p_bucket when 'dm-media' then 2 when 'voice-notes' then 3 else 1 end) as owner) o
$$;
revoke all on function private.may_delete_original(uuid, text, text) from public, anon, authenticated, service_role;

-- Dirección admitida al publicar: un objeto público de esta app en la carpeta de la propia persona, escrito en forma canónica (sin codificar, sin
-- consulta, sin «..»). Los dos servidores locales son los de la pila de desarrollo.
create or replace function private.media_url_is_own(p_url text, p_uid uuid) returns boolean
language sql immutable set search_path = ''
as $$
  select p_url is null or p_url = ''
      or (lower(p_url) ~ ('^(https://klfsgcfoahdtkojyqspd[.]supabase[.]co|http://(127[.]0[.]0[.]1|localhost):54321)'
                          || '/storage/v1/object/public/(avatars|covers|profile-media|post-media|story-media)/' || p_uid::text || '/[^?#%\\]+$')
          and p_url !~ '(^|/)[.]{1,2}(/|$)' and p_url !~ '[\x01-\x20\x7F]')
$$;
revoke all on function private.media_url_is_own(text, uuid) from public, anon, authenticated, service_role;

-- Solo sesiones de cliente (INSERT/UPDATE directo o RPC). Un valor que no cambia no se vuelve a juzgar: los datos anteriores siguen editables.
create or replace function private.publish_media_source_guard() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_new text[]; v_old text[] := '{}';
begin
  if coalesce(auth.role(), '') not in ('authenticated', 'anon') or v_uid is null then return new; end if;
  if tg_table_name = 'posts' then
    v_new := new.media_urls;
    if tg_op = 'UPDATE' then v_old := old.media_urls; end if;
  elsif tg_table_name = 'stories' then
    v_new := array[new.media_url];
    if tg_op = 'UPDATE' then v_old := array[old.media_url]; end if;
  else
    v_new := array[new.avatar_url, new.cover_url];
    if tg_op = 'UPDATE' then v_old := array[old.avatar_url, old.cover_url]; end if;
  end if;
  if exists (select 1 from unnest(v_new) u
              where u is not null and not (u = any (array_remove(v_old, null))) and not private.media_url_is_own(u, v_uid)) then
    raise exception 'media_source_invalid' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function private.publish_media_source_guard() from public, anon, authenticated, service_role;

create or replace trigger trg_publish_media_source_guard before insert or update of media_urls on public.posts for each row execute function private.publish_media_source_guard();
create or replace trigger trg_publish_media_source_guard before insert or update of media_url on public.stories for each row execute function private.publish_media_source_guard();
create or replace trigger trg_publish_media_source_guard before insert or update of avatar_url, cover_url on public.users for each row execute function private.publish_media_source_guard();

CREATE OR REPLACE FUNCTION public.report_evidence_files(p_report uuid)
 RETURNS TABLE(bucket text, path text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'storage'
AS $function$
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
    and (case x.b  -- el archivo es de la persona reportada (mismas formas de ruta que storage_user_object_paths)
          when 'dm-media' then split_part(x.pth, '/', 2) = x.uid
          when 'voice-notes' then split_part(x.pth, '/', 1) = 'room' and split_part(x.pth, '/', 3) = x.uid
          else split_part(x.pth, '/', 1) = x.uid
        end
        -- 312: lo que se publicó o se puso en el perfil se copia aunque sea de otra carpeta. Solo buckets PÚBLICOS: un archivo privado ajeno no se
        -- enseña a nadie nuevo. La copia va a report-evidence, privada.
        or (x.content_type in ('post', 'story', 'user') and x.b in ('avatars', 'covers', 'profile-media', 'post-media', 'story-media')))
    and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth);
$function$;

create or replace function public.evidence_copy_done(p_queue_id uuid, p_entry jsonb default null) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare q record; r record; v_gone boolean;
  s record; v_used boolean; v_deadline timestamptz; v_failed text; v_file uuid; v_fresh boolean;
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
  -- 312: un reporte sobre una persona nunca borra el archivo de otra
  if not private.may_delete_original((select x.reported_user_id from public.reports x where x.id = q.report_id), q.bucket, q.path) then return false; end if;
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
    -- 310: si el barrido (sin límite de tiempo) acaba de comprobar que nadie lo usa, no se repite el recorrido. El veredicto vale 2 minutos:
    -- el barrido llama a evidence-copy al momento.
    v_fresh := exists (select 1 from private.orphan_file_checks c where c.bucket = q.bucket and c.path = q.path and c.unused_at > now() - interval '2 minutes');
    v_used := not v_fresh and exists (select 1 from public.dm_messages m where m.media_url = q.path or m.voice_url = q.path);
    if not v_used and not v_fresh then
      v_deadline := clock_timestamp() + interval '3 seconds';
      for s in
        select m.media_url as url from public.messages m where m.media_url is not null
        union all select x from public.posts p, unnest(p.media_urls) x
        union all select t.media_url from public.stories t where t.media_url is not null
        union all select w.avatar_url from public.users w where w.avatar_url is not null
        union all select w.cover_url from public.users w where w.cover_url is not null  -- 310: la 307 no miraba la portada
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
    select e ->> 'bucket' as copy_bucket, e ->> 'path' as copy_path, e ->> 'src_bucket' as b, e ->> 'src_path' as p, r.reported_user_id as who
      from public.reports r, jsonb_array_elements(r.evidence) e where r.id = any (v_ids)
    union all
    select 'report-evidence', q.report_id || '/' || q.bucket || '/' || q.path, q.bucket, q.path, (select y.reported_user_id from public.reports y where y.id = q.report_id)   -- copia aún pendiente: se cancela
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
    select distinct o.bucket_id, o.name from jsonb_to_recordset(v_files) as x(b text, p text, who uuid)
      join storage.objects o on o.bucket_id = x.b and o.name = x.p
     where x.b in ('post-media', 'voice-notes', 'dm-media', 'match-photos')
       and private.may_delete_original(x.who, x.b, x.p)  -- 312: nunca el archivo de otra persona
    on conflict (bucket, path) do nothing;
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    select null, 'report_evidence_released', 'report', i, 'adult_nudity' from unnest(v_ids) i;
  return cardinality(v_ids);
end;
$function$;
