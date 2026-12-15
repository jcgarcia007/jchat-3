-- 306 · public_profiles respeta la privacidad de cada perfil (auditoría de seguridad 15-dic-2026, M1).
-- No destructiva de esquema e idempotente. Rollback: supabase/rollbacks/306_public_profiles_privacy_rollback.sql
--
-- La vista corre con los permisos de su dueño (SECURITY DEFINER, aviso ERROR del linter) porque la app y el dashboard la usan para poner nombre y foto a
-- OTRAS personas (gente del local, DMs, seguidores, empleados, pedidos) y la tabla users solo deja leer la fila propia. Eso se mantiene: mismas columnas,
-- mismo orden, mismos tipos, nadie deja de aparecer. Lo que cambia es QUÉ campos ve cada quien:
--   · id, username, display_name, avatar_url, profile_theme_id, is_verified, is_private, created_at: siempre (como hoy).
--   · bio y cover_url: solo si can_view_profile(yo, esa persona): yo mismo, una cuenta pública sin bloqueo entre los dos, o una privada a la que sigo.
--     Antes cualquiera con sesión leía la bio de una cuenta privada o de alguien que lo había bloqueado.
--   · city: además, solo si su dueño no apagó «Mostrar ciudad» (users.privacy_settings.showCity = false). Hasta ahora ese interruptor solo escondía
--     la ciudad en la vista previa del propio perfil: a los demás la vista se la seguía dando.
-- anon sigue sin leerla (276). service_role (Edge Functions) no tiene auth.uid(): ve los campos de perfiles públicos y nada de los privados.
create or replace view public.public_profiles as
select
  u.id,
  u.username,
  u.display_name,
  u.avatar_url,
  case when v.full_view then u.cover_url end as cover_url,
  case when v.full_view then u.bio end as bio,
  case
    when v.me then u.city
    when v.full_view and coalesce(u.privacy_settings ->> 'showCity', 'true') <> 'false' then u.city
  end as city,
  u.profile_theme_id,
  u.is_verified,
  u.is_private,
  u.created_at
from public.users u
cross join lateral (
  select
    u.id = (select auth.uid()) as me,
    (u.id = (select auth.uid())
      or ((select auth.uid()) is not null and public.can_view_profile((select auth.uid()), u.id))
      or ((select auth.uid()) is null and not coalesce(u.is_private, false))) as full_view
) v;

-- Los permisos no cambian (create or replace conserva los grants); se reafirman por si la base es nueva.
revoke all on public.public_profiles from anon;
grant select on public.public_profiles to authenticated;
