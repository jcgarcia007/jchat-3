-- Vuelta atrás de la 306: la vista vuelve a dar bio, cover_url y city de todas las personas a cualquiera con sesión (definición de la 245).
create or replace view public.public_profiles as
select u.id, u.username, u.display_name, u.avatar_url, u.cover_url, u.bio, u.city, u.profile_theme_id, u.is_verified, u.is_private, u.created_at
from public.users u;
revoke all on public.public_profiles from anon;
grant select on public.public_profiles to authenticated;
