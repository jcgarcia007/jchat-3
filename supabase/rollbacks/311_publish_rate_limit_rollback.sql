-- Rollback de la 311: quita los disparadores, la función y los índices que añadió. No toca datos. Repetible.
drop trigger if exists trg_publish_rate_limit on public.posts;
drop trigger if exists trg_publish_rate_limit on public.stories;
drop trigger if exists trg_publish_rate_limit on public.messages;
drop trigger if exists trg_publish_rate_limit on public.dm_messages;
drop function if exists private.publish_rate_limit();
drop index if exists public.posts_user_created_idx, public.stories_user_created_idx, public.messages_user_created_idx, public.dm_messages_sender_created_idx;
