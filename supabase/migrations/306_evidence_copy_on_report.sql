-- JChat 3.0 — E6g (2026-12-15): la evidencia se copia cuando se CREA el reporte (no solo al eliminar la cuenta) y las fotos de Match rechazadas por explícitas
-- Si se vuelve a ejecutar la 306 después de la 307, ejecutar la 307 otra vez (la 307 amplía varias de estas funciones).
-- dejan reporte y copia.
-- Reversión: supabase/rollbacks/306_evidence_copy_on_report_rollback.sql · Comprobación: supabase/scripts/306_check.sql · Pruebas: test_306_local.sh y test_306_e2e_local.mjs
-- Idempotente; no borra nada ni cambia columnas existentes (añade una tabla, un esquema, funciones, triggers, dos políticas y un cron; redefine dos funciones).
--
-- ORDEN DE DESPLIEGUE: primero las funciones (evidence-copy, delete-account, moderate-match-photo) y DESPUÉS esta migración. Al revés, la función vieja
-- moderate-match-photo borraría el original antes de copiarlo, y la delete-account vieja no copiaría las fotos de Match.

create schema if not exists private;  -- no expuesto por la API: nadie puede preguntar por RPC si un archivo suyo está reportado
grant usage on schema private to authenticated, service_role;

-- ───────── A. Cola de copia: una fila por archivo nombrado por un reporte en hold ─────────
create table if not exists public.evidence_copy_queue (
  id uuid primary key default gen_random_uuid(),
  report_id uuid not null references public.reports(id) on delete cascade,
  bucket text not null,
  path text not null,
  attempts integer not null default 0,
  last_error text,
  next_attempt_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (report_id, bucket, path)
);
create index if not exists evidence_copy_queue_object_idx on public.evidence_copy_queue (bucket, path);
alter table public.evidence_copy_queue enable row level security;  -- sin políticas: solo service_role
revoke all on table public.evidence_copy_queue from public, anon, authenticated;
grant all on table public.evidence_copy_queue to service_role;

-- ───────── B. La ruta que escribió la persona, como la entiende el servidor de Storage (sin esto, «%79.jpg» o «a/../x.jpg» evitaban la copia) ─────────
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
  if length(v) > 200000 then return p_raw; end if;  -- después de quitar el relleno que el navegador ignora
  v := replace(v, chr(92), '/');
  v := split_part(split_part(v, '?', 1), '#', 1);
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
revoke all on function private.storage_url_text(text) from public, anon, authenticated;

-- ───────── C. Los archivos de UN reporte: la única regla de selección (la usan el alta del reporte y, vía user_held_evidence, delete-account) ─────────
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
    select refs.*, sum(length(refs.val)) over (order by length(refs.val), refs.val rows unbounded preceding) as used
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
                when p.content_type = 'match_photo' then 'match-photos'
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
         or (x.b = 'match-photos' and x.content_type = 'match_photo'))
    and exists (select 1 from storage.objects o where o.bucket_id = x.b and o.name = x.pth)
    and case x.b  -- el archivo es de la persona reportada (mismas formas de ruta que storage_user_object_paths)
          when 'dm-media' then split_part(x.pth, '/', 2) = x.uid
          when 'voice-notes' then split_part(x.pth, '/', 1) = 'room' and split_part(x.pth, '/', 3) = x.uid
          else split_part(x.pth, '/', 1) = x.uid
        end
    and not exists (select 1 from jsonb_array_elements(x.evidence) ev where ev ->> 'src_bucket' = x.b and ev ->> 'src_path' = x.pth);
$$;
revoke all on function public.report_evidence_files(uuid) from public, anon, authenticated;
grant execute on function public.report_evidence_files(uuid) to service_role;

-- ───────── C1. user_held_evidence (vigente: 305) pasa a usar la misma regla; conserva la red de seguridad de la 305 ─────────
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
  ), direct as (
    select h.id, h.content_type, f.bucket as b, f.path as pth
    from held h cross join lateral public.report_evidence_files(h.id) f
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

-- ───────── C2. Al crear un reporte: apuntar sus archivos y avisar a la función (el reporte nunca falla por esto) ─────────
create or replace function public.reports_enqueue_evidence() returns trigger
language plpgsql security definer set search_path = ''
as $$
declare v_ids uuid[]; v_secret text;
begin
  if new.reported_user_id is null or new.snapshot is null then return null; end if;
  begin
    with ins as (
      insert into public.evidence_copy_queue (report_id, bucket, path)
        select new.id, f.bucket, f.path from public.report_evidence_files(new.id) f
      on conflict (report_id, bucket, path) do nothing
      returning id
    ) select array_agg(id) into v_ids from ins;
  exception when query_canceled or others then  -- «others» no atrapa un tiempo agotado y el reporte se perdería
    raise warning 'reports_enqueue_evidence: could not queue (sqlstate %)', sqlstate;
    return null;
  end;
  if v_ids is not null then
    begin
      select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'push_webhook_secret' limit 1;
      if v_secret is not null then
        perform net.http_post(
          url := 'https://klfsgcfoahdtkojyqspd.supabase.co/functions/v1/evidence-copy',
          body := jsonb_build_object('ids', to_jsonb(v_ids)),
          headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
          timeout_milliseconds := 20000);
      end if;
    exception when others then
      raise warning 'reports_enqueue_evidence: could not call evidence-copy (sqlstate %)', sqlstate;  -- el cron lo reintenta
    end;
  end if;
  return null;
end;
$$;
revoke all on function public.reports_enqueue_evidence() from public, anon, authenticated;
create or replace trigger trg_reports_enqueue_evidence after insert on public.reports
  for each row execute function public.reports_enqueue_evidence();

-- ───────── D. Mientras la copia no esté hecha, la app y la web no pueden borrar ni sobrescribir el original ─────────
-- Storage no devuelve error cuando la política impide borrar: la publicación/foto desaparece para todos y el archivo se limpia después.
create or replace function private.evidence_pending(p_bucket text, p_name text) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.evidence_copy_queue q where q.bucket = p_bucket and q.path = p_name) $$;
revoke all on function private.evidence_pending(text, text) from public, anon;
grant execute on function private.evidence_pending(text, text) to authenticated, service_role;

do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'evidence pending delete') then
    create policy "evidence pending delete" on storage.objects as restrictive for delete to authenticated
      using (not private.evidence_pending(bucket_id, name));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'evidence pending update') then
    create policy "evidence pending update" on storage.objects as restrictive for update to authenticated
      using (not private.evidence_pending(bucket_id, name));
  end if;
end $$;

-- ───────── E. Copia hecha: anotar en el reporte, sacar de la cola y decir si el original sobra ─────────
-- El original solo sobra si nadie más espera copiarlo y (foto de Match rechazada) o el contenido reportado ya no existe y nada lo referencia.
-- Nunca avatares, portadas ni reportes de persona.
create or replace function public.evidence_copy_done(p_queue_id uuid, p_entry jsonb default null) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare q record; r record; v_gone boolean;
begin
  delete from public.evidence_copy_queue where id = p_queue_id returning report_id, bucket, path into q;
  if not found then return false; end if;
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
    return r.content_type = 'match_photo' and not exists (select 1 from public.match_photos p where p.path = q.path and p.status <> 'rejected');
  end if;
  if q.bucket not in ('post-media', 'profile-media', 'voice-notes', 'dm-media') or r.content_id is null then return false; end if;
  v_gone := case r.content_type
    when 'post' then not exists (select 1 from public.posts x where x.id = r.content_id)
    when 'message' then not exists (select 1 from public.messages x where x.id = r.content_id)
    when 'dm_message' then not exists (select 1 from public.dm_messages x where x.id = r.content_id)
    when 'story' then not exists (select 1 from public.stories x where x.id = r.content_id)
    else false end;
  if not v_gone then return false; end if;
  return not exists (select 1 from public.messages m where strpos(coalesce(m.media_url, '') || ' ' || coalesce(private.storage_url_text(m.media_url), ''), q.path) > 0)
     and not exists (select 1 from public.dm_messages m where m.media_url = q.path or m.voice_url = q.path)
     and not exists (select 1 from public.posts p, unnest(p.media_urls) u where strpos(u || ' ' || private.storage_url_text(u), q.path) > 0)
     and not exists (select 1 from public.stories s where strpos(coalesce(s.media_url, '') || ' ' || coalesce(private.storage_url_text(s.media_url), ''), q.path) > 0)
     and not exists (select 1 from public.users u where strpos(coalesce(u.avatar_url, '') || ' ' || coalesce(private.storage_url_text(u.avatar_url), ''), q.path) > 0);
end;
$$;
revoke all on function public.evidence_copy_done(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.evidence_copy_done(uuid, jsonb) to service_role;

-- ───────── F. Reintentos (como evidence_purge_retry) ─────────
create or replace function public.evidence_copy_retry() returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_secret text; v_ids uuid[];
begin
  begin  -- red: un reporte reciente cuyo encolado falló se vuelve a apuntar
    insert into public.evidence_copy_queue (report_id, bucket, path)
      select r.id, f.bucket, f.path from public.reports r cross join lateral public.report_evidence_files(r.id) f
       where r.created_at > now() - interval '2 days' and r.snapshot is not null
    on conflict (report_id, bucket, path) do nothing;
  exception when others then
    raise warning 'evidence_copy_retry: could not reconcile (sqlstate %)', sqlstate;
  end;
  -- 6 intentos y sigue sin copiarse: se registra UNA vez; la fila no se borra (el original sigue protegido) y se sigue intentando cada 6 h
  insert into public.security_logs (actor_id, action, target_type, target_id, detail)
    select null, 'evidence_copy_failing', 'evidence_copy_queue', q.id, q.bucket from public.evidence_copy_queue q
     where q.attempts >= 6
       and not exists (select 1 from public.security_logs l where l.action = 'evidence_copy_failing' and l.target_id = q.id);
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'push_webhook_secret' limit 1;
  if v_secret is null then return 0; end if;
  with due as (
    select id from public.evidence_copy_queue where next_attempt_at <= now() order by next_attempt_at limit 50 for update skip locked
  ), upd as (
    update public.evidence_copy_queue q
       set attempts = q.attempts + 1, next_attempt_at = now() + make_interval(mins => least(5 * (q.attempts + 1), 360))
      from due where q.id = due.id
    returning q.id
  ) select array_agg(id) into v_ids from upd;
  if v_ids is null then return 0; end if;
  perform net.http_post(
    url := 'https://klfsgcfoahdtkojyqspd.supabase.co/functions/v1/evidence-copy',
    body := jsonb_build_object('ids', to_jsonb(v_ids)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 20000);
  return cardinality(v_ids);
end;
$$;
revoke all on function public.evidence_copy_retry() from public, anon, authenticated;
grant execute on function public.evidence_copy_retry() to service_role;

do $$ begin
  if not exists (select 1 from cron.job where jobname = 'evidence-copy-retry') then
    perform cron.schedule('evidence-copy-retry', '*/5 * * * *', 'select public.evidence_copy_retry()');
  end if;
end $$;

-- ───────── G. Foto de Match rechazada por explícita: reporte automático (la Edge Function ya no borra el original; lo borra evidence-copy tras copiarlo) ─────────
create or replace function public.match_photo_auto_report() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  -- Sin «exception»: si el reporte no se puede crear, el rechazo se revierte, la foto sigue pendiente (no la ve nadie) y el cron de moderación reintenta.
    insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
    select null, new.user_id, 'match_photo', new.id, 'sexual_content', 'Automatic report: explicit photo rejected from a Match profile.',
           jsonb_build_object('media_url', new.path, 'created_at', new.created_at, 'cause', new.rejection_reason, 'scores', new.moderation),
           'urgent', 'pending'
     where not exists (select 1 from public.reports r where r.content_type = 'match_photo' and r.content_id = new.id and r.snapshot ->> 'media_url' = new.path);
  return null;
end;
$$;
revoke all on function public.match_photo_auto_report() from public, anon, authenticated;
create or replace trigger trg_match_photo_auto_report after update of status on public.match_photos
  for each row when (new.status = 'rejected' and new.rejection_reason = 'auto_explicit' and old.status is distinct from new.status)
  execute function public.match_photo_auto_report();

-- ───────── H. chat_media_paths_in_use (vigente: 305): no borrar lo pendiente de copiar; liberar el original ya copiado ─────────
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
revoke all on function public.chat_media_paths_in_use(text, text[]) from public, anon, authenticated;
grant execute on function public.chat_media_paths_in_use(text, text[]) to service_role;

-- ───────── I. Lo que ya existe: reportes en hold sin copia, y fotos de Match rechazadas entre el despliegue de la función y esta migración ─────────
insert into public.evidence_copy_queue (report_id, bucket, path)
  select h.report_id, h.src_bucket, h.src_path
    from (select distinct reported_user_id as u from public.reports
           where reported_user_id is not null and public.report_in_hold(status, reason, resolution, resolved_at, created_at)) p
    cross join lateral public.user_held_evidence(p.u) h
on conflict (report_id, bucket, path) do nothing;

insert into public.reports (reporter_id, reported_user_id, content_type, content_id, reason, details, snapshot, priority, status)
  select null, m.user_id, 'match_photo', m.id, 'sexual_content', 'Automatic report: explicit photo rejected from a Match profile.',
         jsonb_build_object('media_url', m.path, 'created_at', m.created_at, 'cause', m.rejection_reason, 'scores', m.moderation), 'urgent', 'pending'
    from public.match_photos m
   where m.status = 'rejected' and m.rejection_reason = 'auto_explicit'
     and exists (select 1 from storage.objects o where o.bucket_id = 'match-photos' and o.name = m.path)
     and not exists (select 1 from public.reports r where r.content_type = 'match_photo' and r.content_id = m.id and r.snapshot ->> 'media_url' = m.path);
