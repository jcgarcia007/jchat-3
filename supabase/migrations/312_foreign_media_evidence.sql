-- E6l · 312: un archivo de otra cuenta ya no evita la copia de evidencia.
-- Antes: subir con A, publicar con B la dirección, borrar con A: al reportar la publicación de B no se copiaba nada (report_evidence_files solo
-- aceptaba archivos de la carpeta de la persona reportada). Ahora: (1) al publicar solo se admiten archivos propios de los buckets públicos de la
-- app; (2) lo ya publicado con un archivo ajeno de un bucket público se copia igual, y nunca se borra el original de otra persona.
-- Requiere la 310 (que ya lleva la protección «nunca borrar el archivo de otra persona»). No destructiva y repetible.
set local lock_timeout = '5s';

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
