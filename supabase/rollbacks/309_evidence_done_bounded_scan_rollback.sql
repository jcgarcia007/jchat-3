-- Rollback de la 309: evidence_copy_done vuelve a ser exactamente la de la 307 (md5 825b3e61d6ea2bfbb3b4887c20c31a1d). No toca datos. Repetible.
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
revoke all on function public.evidence_copy_done(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.evidence_copy_done(uuid, jsonb) to service_role;
