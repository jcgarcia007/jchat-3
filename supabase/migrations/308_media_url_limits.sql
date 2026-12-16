-- E6j · 308: tamaño y cantidad de las direcciones de archivo al publicar (cierra en el origen los dos huecos de E6i §5).
--
--  Reglas (solo columnas que leen report_evidence_files, evidence_copy_done, chat_media_paths_in_use, user_held_evidence o el snapshot de un reporte):
--    · cada dirección o ruta: máximo 2048 caracteres y sin caracteres de control (\x01–\x1F, \x7F);
--    · posts.media_urls: máximo 10 elementos (hoy la app y la web publican 4) y de UNA dimensión: con una lista anidada, el snapshot del reporte
--      guarda un arreglo donde report_evidence_files espera un texto y la evidencia no se copiaba (revisión independiente de E6j);
--    · messages.metadata: máximo 16 384 bytes. Fuera quedan los tipos tod_* (los escribe solo el servidor — messages_type_guard se lo impide
--      al cliente — y crecen con los aplausos).
--  Son CHECK: valen para INSERT, UPDATE, RPC y service_role, y ningún rol de la API puede saltarlos. No se recorta ni se corrige nada: se rechaza
--  con 23514 y el nombre de la restricción (…_too_long, …_control_chars, …_too_many_media, …_too_large).
--  No se tocan 306/307: la normalización y el presupuesto de 1 000 000 siguen como segunda barrera.
--  No destructiva e idempotente. Rollback: supabase/rollbacks/308_media_url_limits_rollback.sql. Antes de aplicar: supabase/scripts/308_precheck.sql.

set local lock_timeout = '5s';

-- Un CHECK no admite subconsultas: las listas pasan por dos funciones. Van en «private» (no son RPC). cardinality/unnest cuentan TODOS los
-- elementos, también si llegara una lista de dos dimensiones.
create or replace function private.media_urls_within_limit(p_urls text[])
 returns boolean language sql immutable parallel safe set search_path to ''
as $$ select not exists (select 1 from unnest(p_urls) u where char_length(u) > 2048) $$;

create or replace function private.media_urls_without_control_chars(p_urls text[])
 returns boolean language sql immutable parallel safe set search_path to ''
as $$ select not exists (select 1 from unnest(p_urls) u where u ~ '[\x01-\x1F\x7F]') $$;

-- quien escribe la fila ejecuta la función del CHECK
revoke all on function private.media_urls_within_limit(text[]) from public;
revoke all on function private.media_urls_without_control_chars(text[]) from public;
grant execute on function private.media_urls_within_limit(text[]) to anon, authenticated, service_role;
grant execute on function private.media_urls_without_control_chars(text[]) to anon, authenticated, service_role;

do $mig$
declare r record;
begin
  for r in
    select * from (values
      ('messages',     'messages_media_url_too_long',          'char_length(media_url) <= 2048'),
      ('messages',     'messages_media_url_control_chars',     $c$media_url !~ '[\x01-\x1F\x7F]'$c$),
      ('messages',     'messages_metadata_too_large',          $c$type like 'tod\_%' or octet_length(metadata::text) <= 16384$c$),
      ('dm_messages',  'dm_messages_media_url_too_long',       'char_length(media_url) <= 2048'),
      ('dm_messages',  'dm_messages_media_url_control_chars',  $c$media_url !~ '[\x01-\x1F\x7F]'$c$),
      ('dm_messages',  'dm_messages_voice_url_too_long',       'char_length(voice_url) <= 2048'),
      ('dm_messages',  'dm_messages_voice_url_control_chars',  $c$voice_url !~ '[\x01-\x1F\x7F]'$c$),
      ('posts',        'posts_media_urls_one_dimension',       'coalesce(array_ndims(media_urls), 1) = 1'),
      ('posts',        'posts_media_urls_too_many_media',      'cardinality(media_urls) <= 10'),
      ('posts',        'posts_media_url_too_long',             'private.media_urls_within_limit(media_urls)'),
      ('posts',        'posts_media_url_control_chars',        'private.media_urls_without_control_chars(media_urls)'),
      ('stories',      'stories_media_url_too_long',           'char_length(media_url) <= 2048'),
      ('stories',      'stories_media_url_control_chars',      $c$media_url !~ '[\x01-\x1F\x7F]'$c$),
      ('users',        'users_avatar_url_too_long',            'char_length(avatar_url) <= 2048'),
      ('users',        'users_avatar_url_control_chars',       $c$avatar_url !~ '[\x01-\x1F\x7F]'$c$),
      ('users',        'users_cover_url_too_long',             'char_length(cover_url) <= 2048'),
      ('users',        'users_cover_url_control_chars',        $c$cover_url !~ '[\x01-\x1F\x7F]'$c$),
      ('match_photos', 'match_photos_path_too_long',           'char_length(path) <= 2048'),
      ('match_photos', 'match_photos_path_control_chars',      $c$path !~ '[\x01-\x1F\x7F]'$c$)
    ) as t(tab, con, expr)
  loop
    if not exists (select 1 from pg_constraint c where c.conname = r.con and c.conrelid = format('public.%I', r.tab)::regclass) then
      execute format('alter table public.%I add constraint %I check (%s) not valid', r.tab, r.con, r.expr);
    end if;
    execute format('alter table public.%I validate constraint %I', r.tab, r.con);  -- sin efecto si ya está validada
  end loop;
end
$mig$;
