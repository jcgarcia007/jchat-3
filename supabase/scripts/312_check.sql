-- E6l · 312: precheck y comprobación (solo lectura).
-- ANTES de aplicar (la 310 va primero). 1) md5 de partida: report_evidence_files 88a3217c429979b07c4ad53d4d65b06c.
select proname, md5(prosrc) from pg_proc where proname = 'report_evidence_files';
-- 2) direcciones ya guardadas que hoy no se admitirían al publicar (siguen funcionando; solo importa si la app vuelve a ESCRIBIRLAS distintas).
with v(tabla, uid, url) as (
  select 'posts', p.user_id, u from public.posts p, unnest(p.media_urls) u
  union all select 'stories', s.user_id, s.media_url from public.stories s
  union all select 'users.avatar_url', u.id, u.avatar_url from public.users u
  union all select 'users.cover_url', u.id, u.cover_url from public.users u
)
select tabla, count(*) as total,
       count(*) filter (where url !~* ('^https://klfsgcfoahdtkojyqspd[.]supabase[.]co/storage/v1/object/public/(avatars|covers|profile-media|post-media|story-media)/' || uid || '/[^?#%\\]+$')) as no_cumplen,
       count(*) filter (where url ~* '/storage/v1/object/public/' and url !~* ('/public/[^/]+/' || uid || '/')) as de_otra_carpeta
  from v where url is not null and url <> '' group by tabla order by tabla;
-- DESPUÉS: deben dar t
select 'tres disparadores de origen' as comprobacion, count(*) = 3 as ok from pg_trigger where tgname = 'trg_publish_media_source_guard' and tgenabled = 'O';
select 'md5' as comprobacion, proname, md5(prosrc) from pg_proc where proname in ('report_evidence_files', 'publish_media_source_guard', 'media_url_is_own') order by 2;
