-- 281 · Seguridad L1-2: una foto con fila no se puede sustituir + el bloqueo funciona en comentarios y «me gusta»
-- ESTADO: NO APLICADA. La aplica Planning por MCP cuando Juan diga «aplica 281».
-- Hallazgos: P07A-04 (parte A) · P07A-02 (parte B).
-- No destructiva y re-ejecutable: no borra ni cambia datos. Todo son políticas AS RESTRICTIVE (se suman a las existentes) para authenticated;
-- service_role (delete-account, purgas, moderación, borrado de super-admin) no se ve afectado.

-- ─────────────────────────── parte A: rutas con fila en match-photos / dm-media ───────────────────────────
-- ¿Hay alguna fila que apunte a este objeto? SECURITY DEFINER: debe ver filas ocultas, rechazadas y de otros. Solo devuelve booleano.
create or replace function public.media_path_referenced(p_bucket text, p_name text) returns boolean
  language sql stable security definer set search_path = '' as $$
  select case p_bucket
    when 'match-photos' then exists (select 1 from public.match_photos p where p.path = p_name)
    when 'dm-media' then exists (select 1 from public.dm_messages m where m.media_url = p_name)
                      or exists (select 1 from public.dm_messages m where m.voice_url = p_name)
    else false
  end;
$$;
revoke all on function public.media_path_referenced(text, text) from public, anon;
grant execute on function public.media_path_referenced(text, text) to authenticated, service_role;

create index if not exists idx_dm_messages_media_url on public.dm_messages (media_url) where media_url is not null;
create index if not exists idx_dm_messages_voice_url on public.dm_messages (voice_url) where voice_url is not null;

-- INSERT: no se puede (re)subir ni copiar hacia una ruta con fila. UPDATE: hoy no hay política permisiva en estos buckets; se cierra igual
-- (mover, renombrar, upsert). DELETE: el objeto no se borra mientras exista la fila. Los clientes borran PRIMERO la fila (deleteMatchPhoto) y no
-- borran objetos de DM, así que no se rompe nada; además cierra la subida con URL firmada obtenida antes (no pasa por RLS al subir).
do $mig$
begin
  if not exists (select 1 from pg_policy where polrelid = 'storage.objects'::regclass and polname = 'l1 referenced media insert') then
    create policy "l1 referenced media insert" on storage.objects as restrictive for insert to authenticated
      with check (bucket_id not in ('match-photos', 'dm-media') or not public.media_path_referenced(bucket_id, name));
  end if;
  if not exists (select 1 from pg_policy where polrelid = 'storage.objects'::regclass and polname = 'l1 referenced media update') then
    create policy "l1 referenced media update" on storage.objects as restrictive for update to authenticated
      using (bucket_id not in ('match-photos', 'dm-media') or not public.media_path_referenced(bucket_id, name))
      with check (bucket_id not in ('match-photos', 'dm-media') or not public.media_path_referenced(bucket_id, name));
  end if;
  if not exists (select 1 from pg_policy where polrelid = 'storage.objects'::regclass and polname = 'l1 referenced media delete') then
    create policy "l1 referenced media delete" on storage.objects as restrictive for delete to authenticated
      using (bucket_id not in ('match-photos', 'dm-media') or not public.media_path_referenced(bucket_id, name));
  end if;

-- ─────────────────────────── parte B: bloqueo en comentarios y «me gusta» ───────────────────────────
  -- Escribir: el post tiene que ser VISIBLE para quien escribe (el exists corre con su RLS: posts_read o posts_read_business, más «hide hidden»)
  -- y sin bloqueo en ninguna dirección (is_blocked es simétrica) con el autor real del post (posts.user_id, también si publica como local).
  if not exists (select 1 from pg_policy where polrelid = 'public.comments'::regclass and polname = 'l1 visible post insert') then
    create policy "l1 visible post insert" on public.comments as restrictive for insert to authenticated
      with check (exists (select 1 from public.posts p where p.id = comments.post_id and not public.is_blocked((select auth.uid()), p.user_id)));
  end if;
  if not exists (select 1 from pg_policy where polrelid = 'public.post_likes'::regclass and polname = 'l1 visible post insert') then
    create policy "l1 visible post insert" on public.post_likes as restrictive for insert to authenticated
      with check (exists (select 1 from public.posts p where p.id = post_likes.post_id and not public.is_blocked((select auth.uid()), p.user_id)));
  end if;
  -- Leer: no se ven comentarios ni «me gusta» de personas con bloqueo en cualquier dirección. Nada se borra.
  if not exists (select 1 from pg_policy where polrelid = 'public.comments'::regclass and polname = 'l1 hide blocked') then
    create policy "l1 hide blocked" on public.comments as restrictive for select to authenticated
      using (user_id = (select auth.uid()) or not public.is_blocked((select auth.uid()), user_id));
  end if;
  if not exists (select 1 from pg_policy where polrelid = 'public.post_likes'::regclass and polname = 'l1 hide blocked') then
    create policy "l1 hide blocked" on public.post_likes as restrictive for select to authenticated
      using (user_id = (select auth.uid()) or not public.is_blocked((select auth.uid()), user_id));
  end if;
end
$mig$;

-- Contadores: no hay columnas ni disparadores de conteo. megaphone_feed, getLikeCount y el dashboard cuentan con la RLS del que lee
-- (megaphone_feed NO es SECURITY DEFINER), así que descuentan lo mismo que las listas ocultan. Sin índice nuevo para el bloqueo: is_blocked usa el único
-- (blocker_id, blocked_id) en sus dos ramas; el exists sobre posts va por su clave primaria.

-- ─────────────────────────── ROLLBACK (comentado; destructivo: lo ejecuta Juan en el SQL Editor) ───────────────────────────
-- drop policy if exists "l1 referenced media insert" on storage.objects;
-- drop policy if exists "l1 referenced media update" on storage.objects;
-- drop policy if exists "l1 referenced media delete" on storage.objects;
-- drop policy if exists "l1 visible post insert" on public.comments;
-- drop policy if exists "l1 visible post insert" on public.post_likes;
-- drop policy if exists "l1 hide blocked" on public.comments;
-- drop policy if exists "l1 hide blocked" on public.post_likes;
-- drop function if exists public.media_path_referenced(text, text);
-- Archivo completo (también quita los dos índices):
-- supabase/rollbacks/281_security_l1_media_blocks_rollback.sql (probado por supabase/scripts/test_281_local.sh).
