-- E6j · 308: ANTES de aplicar (solo lectura). «fuera» debe ser 0 en todas las filas; si alguna no lo es, la migración fallaría al validar
-- (no cambia nada: la transacción entera se deshace) y hay que mirar ese dato antes.
with v(col, val, max_len) as (
  select 'messages.media_url', media_url, 2048 from public.messages
  union all select 'dm_messages.media_url', media_url, 2048 from public.dm_messages
  union all select 'dm_messages.voice_url', voice_url, 2048 from public.dm_messages
  union all select 'posts.media_urls (cada elemento)', u, 2048 from public.posts, unnest(media_urls) u
  union all select 'stories.media_url', media_url, 2048 from public.stories
  union all select 'users.avatar_url', avatar_url, 2048 from public.users
  union all select 'users.cover_url', cover_url, 2048 from public.users
  union all select 'match_photos.path', path, 2048 from public.match_photos
)
select n.col as columna, count(v.val) as con_valor, coalesce(max(char_length(v.val)), 0) as mas_larga,
       count(*) filter (where char_length(v.val) > v.max_len or v.val ~ '[\x01-\x1F\x7F]') as fuera
  from unnest(array['messages.media_url', 'dm_messages.media_url', 'dm_messages.voice_url', 'posts.media_urls (cada elemento)',
                    'stories.media_url', 'users.avatar_url', 'users.cover_url', 'match_photos.path']) as n(col)
  left join v on v.col = n.col
 group by n.col
union all
select 'posts.media_urls (elementos)', count(*), coalesce(max(cardinality(media_urls)), 0), count(*) filter (where cardinality(media_urls) > 10) from public.posts
union all
select 'posts.media_urls (de más de una dimensión)', count(*), coalesce(max(array_ndims(media_urls)), 0), count(*) filter (where array_ndims(media_urls) > 1) from public.posts
union all
-- snapshots ya guardados con una lista anidada: su archivo no se copió (la 308 no los cambia)
select 'reports.snapshot (media_urls anidado)', count(*), 0, count(*) filter (where exists (select 1 from jsonb_array_elements(r.snapshot -> 'media_urls') e where jsonb_typeof(e) = 'array'))
  from public.reports r where jsonb_typeof(r.snapshot -> 'media_urls') = 'array'
union all
select 'messages.metadata (bytes, sin tod_*)', count(*), coalesce(max(octet_length(metadata::text)), 0), count(*) filter (where octet_length(metadata::text) > 16384)
  from public.messages where type not like 'tod\_%'
order by 1;
