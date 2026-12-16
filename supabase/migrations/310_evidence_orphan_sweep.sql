-- E6l · 310: barrido de los originales de contenido reportado y ya borrado que se quedaron en Storage.
-- Cuando el recorrido de evidence_copy_done no terminaba (309), el original se quedaba para siempre. Un cron, como postgres y sin límite de tiempo,
-- los vuelve a comprobar TODOS en una sola pasada (cada dirección se normaliza una vez, haya los archivos que haya) y entrega los que nadie usa a
-- evidence-copy, que ya borra en cualquiera de estos buckets: no hay que desplegar ninguna función. No destructiva y repetible.
set local lock_timeout = '5s';

create table if not exists private.orphan_file_checks (
  bucket text not null,
  path text not null,
  report_id uuid not null,
  unused_at timestamptz,                            -- último veredicto «nadie lo usa»
  next_check_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  primary key (bucket, path)
);
alter table private.orphan_file_checks enable row level security;  -- sin políticas: solo las funciones security definer
revoke all on table private.orphan_file_checks from public, anon, authenticated, service_role;

create or replace function public.evidence_orphan_sweep() returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_paths text[]; v_used text[]; v_ids uuid[]; v_secret text; i integer;
begin
  delete from private.orphan_file_checks c
   where not exists (select 1 from storage.objects o where o.bucket_id = c.bucket and o.name = c.path)
      or not exists (select 1 from public.reports r where r.id = c.report_id);
  -- candidatos: copia ya anotada, archivo de la persona reportada, contenido que ya no existe y el original aún en Storage
  insert into private.orphan_file_checks (bucket, path, report_id)
    select distinct on (o.bucket_id, o.name) o.bucket_id, o.name, r.id
      from public.reports r
      cross join lateral jsonb_array_elements(r.evidence) e
      join storage.objects o on o.bucket_id = e ->> 'src_bucket' and o.name = e ->> 'src_path'
     where o.bucket_id in ('post-media', 'profile-media', 'voice-notes', 'dm-media') and r.content_id is not null
       and coalesce(r.evidence_copied_at, r.created_at) < now() - interval '10 minutes'  -- lo reciente lo lleva el camino normal
       and split_part(o.name, '/', case o.bucket_id when 'dm-media' then 2 when 'voice-notes' then 3 else 1 end) = r.reported_user_id::text
       and case r.content_type
             when 'post' then not exists (select 1 from public.posts x where x.id = r.content_id)
             when 'message' then not exists (select 1 from public.messages x where x.id = r.content_id)
             when 'dm_message' then not exists (select 1 from public.dm_messages x where x.id = r.content_id)
             when 'story' then not exists (select 1 from public.stories x where x.id = r.content_id)
             else false end
     order by o.bucket_id, o.name, r.created_at
  on conflict (bucket, path) do nothing;

  select array_agg(d.path) into v_paths from (select c.path from private.orphan_file_checks c where c.next_check_at <= now() order by c.next_check_at limit 500) d;
  if v_paths is null then return 0; end if;

  -- «en uso»: cualquier columna de direcciones, una copia pendiente o un reporte en hold que lo nombre y aún no tenga su copia
  with urls(u) as (
    select m.media_url from public.messages m
    union select m.media_url from public.dm_messages m
    union select m.voice_url from public.dm_messages m
    union select x from public.posts p, unnest(p.media_urls) x
    union select s.media_url from public.stories s
    union select w.avatar_url from public.users w
    union select w.cover_url from public.users w
    union select m.path from public.match_photos m
    union select b.cover_url from public.businesses b
    union select b.logo_url from public.businesses b
    union select b.icon_url from public.businesses b
    union select b.external_menu_url from public.businesses b
    union select x from public.businesses b, unnest(b.gallery_urls) x
    union select m.image_url from public.menu_items m
    union select m.photo_url from public.menu_items m
    union select j #>> '{}' from public.menu_items m, jsonb_path_query(m.images, 'strict $.** ? (@.type() == "string")') j
    union select m.url from public.menu_item_photos m
    union select m.storage_path from public.menu_item_photos m
    union select m.icon_url from public.menu_categories m
    union select c.image_url from public.product_catalog c
    union select r.icon from public.rooms r
    union select v.selfie_url from public.business_verifications v
  ), texts as materialized (
    select u || ' ' || coalesce(private.storage_url_text(u), '') as t from urls where u <> ''
  )
  select coalesce(array_agg(p), '{}') into v_used from unnest(v_paths) p
   where exists (select 1 from texts where strpos(texts.t, p) > 0)
      or exists (select 1 from public.evidence_copy_queue q where q.path = p)
      or exists (select 1 from public.reports r
                  where r.snapshot is not null and public.report_in_hold(r.status, r.reason, r.resolution, r.resolved_at, r.created_at)
                    and strpos(r.snapshot::text, p) > 0
                    and not exists (select 1 from jsonb_array_elements(r.evidence) e where e ->> 'src_path' = p));

  update private.orphan_file_checks c
     set unused_at = case when c.path = any (v_used) then null else clock_timestamp() end,
         next_check_at = now() + case when c.path = any (v_used) then interval '24 hours' else interval '1 hour' end
   where c.path = any (v_paths);

  with ins as (
    insert into public.evidence_copy_queue (report_id, bucket, path, next_attempt_at)
      select c.report_id, c.bucket, c.path, now() + interval '5 minutes' from private.orphan_file_checks c
       where c.path = any (v_paths) and not (c.path = any (v_used))
    on conflict (report_id, bucket, path) do nothing
    returning id
  ) select array_agg(id) into v_ids from ins;
  if v_ids is null then return 0; end if;

  -- evidence-copy (ya desplegada): la copia está anotada, así que solo llama a evidence_copy_done y borra el original. Lotes de 50.
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'push_webhook_secret' limit 1;
  if v_secret is not null then
    for i in 0 .. (cardinality(v_ids) - 1) / 50 loop
      perform net.http_post(
        url := 'https://klfsgcfoahdtkojyqspd.supabase.co/functions/v1/evidence-copy',
        body := jsonb_build_object('ids', to_jsonb(v_ids[i * 50 + 1 : i * 50 + 50])),
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
        timeout_milliseconds := 20000);
    end loop;
  end if;
  return cardinality(v_ids);
end;
$$;
revoke all on function public.evidence_orphan_sweep() from public, anon, authenticated, service_role;

select cron.schedule('evidence-orphan-sweep', '*/10 * * * *', 'select public.evidence_orphan_sweep()');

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
