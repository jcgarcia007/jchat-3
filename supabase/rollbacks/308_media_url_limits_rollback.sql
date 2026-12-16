-- Rollback de la 308: quita las 19 restricciones y las dos funciones. No toca datos. Repetible.
alter table public.messages
  drop constraint if exists messages_media_url_too_long,
  drop constraint if exists messages_media_url_control_chars,
  drop constraint if exists messages_metadata_too_large;
alter table public.dm_messages
  drop constraint if exists dm_messages_media_url_too_long,
  drop constraint if exists dm_messages_media_url_control_chars,
  drop constraint if exists dm_messages_voice_url_too_long,
  drop constraint if exists dm_messages_voice_url_control_chars;
alter table public.posts
  drop constraint if exists posts_media_urls_one_dimension,
  drop constraint if exists posts_media_urls_too_many_media,
  drop constraint if exists posts_media_url_too_long,
  drop constraint if exists posts_media_url_control_chars;
alter table public.stories
  drop constraint if exists stories_media_url_too_long,
  drop constraint if exists stories_media_url_control_chars;
alter table public.users
  drop constraint if exists users_avatar_url_too_long,
  drop constraint if exists users_avatar_url_control_chars,
  drop constraint if exists users_cover_url_too_long,
  drop constraint if exists users_cover_url_control_chars;
alter table public.match_photos
  drop constraint if exists match_photos_path_too_long,
  drop constraint if exists match_photos_path_control_chars;
drop function if exists private.media_urls_within_limit(text[]);
drop function if exists private.media_urls_without_control_chars(text[]);
