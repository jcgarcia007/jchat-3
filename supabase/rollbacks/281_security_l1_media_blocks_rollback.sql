-- Rollback de 281. DESTRUCTIVO: lo ejecuta Juan en el SQL Editor.
drop policy if exists "l1 referenced media insert" on storage.objects;
drop policy if exists "l1 referenced media update" on storage.objects;
drop policy if exists "l1 referenced media delete" on storage.objects;
drop policy if exists "l1 visible post insert" on public.comments;
drop policy if exists "l1 visible post insert" on public.post_likes;
drop policy if exists "l1 hide blocked" on public.comments;
drop policy if exists "l1 hide blocked" on public.post_likes;
drop function if exists public.media_path_referenced(text, text);
drop index if exists public.idx_dm_messages_media_url;
drop index if exists public.idx_dm_messages_voice_url;
