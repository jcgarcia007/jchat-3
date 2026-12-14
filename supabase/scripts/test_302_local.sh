#!/usr/bin/env bash
# Prueba LOCAL de la migración 302 (un apodo no puede ser igual al nombre con el que se ve a otra persona presente).
# TODO en UNA transacción que termina en ROLLBACK: aplica 298-302 dentro de ella. Solo contra el contenedor local.
#   bash supabase/scripts/test_302_local.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running"; exit 2; }
S="$ROOT/supabase/migrations"
M="$S/302_nickname_vs_shown_names.sql"
R="$ROOT/supabase/rollbacks/302_nickname_vs_shown_names_rollback.sql"
TMP=$(mktemp)
{
printf '\\set ON_ERROR_STOP on\n'
cat "$ROOT/supabase/tests/_helpers.sql"
cat "$S/298_table_visibility.sql" "$S/299_table_room_people.sql" "$S/300_table_off_sticks_and_views_2min.sql" "$S/301_venue_identities.sql"
cat <<'SQL'
-- 1 dueño · 2 empleado · 4 B (quien pide apodo) · 5 A («Carlos Pérez») · 6 una sola letra
select pg_temp.seed_user(n) from generate_series(1, 6) n;
create function pg_temp.biz() returns uuid language sql as $$ select 'e3020000-0000-4000-8000-0000000000a0'::uuid $$;
create function pg_temp.i(n int) returns uuid language sql as $$ select ('e3020000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
set local session_replication_role = replica;
insert into public.businesses (id, owner_id, name, slug, lat, lng, geofence_radius_m, is_active) values
 (pg_temp.biz(), pg_temp.uid(1), 'Bar Prueba', 't302', 40.0, -74.0, 100, true);
insert into public.employees (business_id, user_id, role, status) values (pg_temp.biz(), pg_temp.uid(2), 'waiter', 'active');
update public.users u set display_name = v.d, username = v.h
  from (values (1, 'Olga Dueña', 'olgad'), (2, 'Marta Ruiz', 'martar'), (4, 'Beatriz Gómez', 'beag'), (5, 'Carlos Pérez', 'carlosp'), (6, 'Q', 'letraq')) v(n, d, h)
 where u.id = pg_temp.uid(v.n);
set local session_replication_role = origin;
insert into public.rooms (id, business_id, name, is_main) values (pg_temp.i(101), pg_temp.biz(), 'Main', true), (pg_temp.i(102), pg_temp.biz(), 'Terraza', false);
grant execute on function pg_temp.i(integer), pg_temp.biz(), pg_temp.uid(integer), pg_temp.as_service(), pg_temp.as_user(uuid), pg_temp.t_ok(boolean,text,text) to anon, authenticated;

-- entrar como en producción: la fila la crea una RPC que llama la propia persona (auth.uid() = quien entra)
create function pg_temp.enter(p_user int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.uid(p_user), 'role', 'authenticated')::text, true);
  insert into public.room_geo_presence (room_id, user_id, expires_at) values (pg_temp.i(101), pg_temp.uid(p_user), now() + interval '10 minutes')
  on conflict (room_id, user_id) do update set expires_at = excluded.expires_at;
  perform set_config('request.jwt.claims', '', true);
end $$;
create function pg_temp.leave_(p_user int) returns void language sql as $$ delete from public.room_geo_presence where user_id = pg_temp.uid(p_user) $$;
create function pg_temp.forget(p_user int) returns void language sql as $$ delete from public.venue_identities where user_id = pg_temp.uid(p_user) $$;
create function pg_temp.setn(p_user int, p_mode text, p_nick text default null) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.as_user(pg_temp.uid(p_user));
  begin v := 'OK ' || (public.set_venue_identity(pg_temp.biz(), p_mode, p_nick)->>'display_name');
  exception when others then v := sqlerrm; end;
  perform pg_temp.as_service();
  return v;
end $$;
-- B olvida lo suyo y pide un apodo
create function pg_temp.b(p_nick text) returns text language plpgsql as $$
begin perform pg_temp.forget(4); return pg_temp.setn(4, 'nickname', p_nick); end $$;
create function pg_temp.mine(p_user int) returns jsonb language plpgsql as $$
declare v jsonb;
begin perform pg_temp.as_user(pg_temp.uid(p_user)); v := public.my_venue_identity(pg_temp.biz()); perform pg_temp.as_service(); return v; end $$;
create function pg_temp.fn_md5(p text) returns text language sql as $$ select md5(prosrc) from pg_proc where oid = p::regprocedure $$;
SQL
cat "$M" "$M"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.venue_nick_clashes_shown(uuid,uuid,text)') is not null
   and not coalesce(has_function_privilege('authenticated', to_regprocedure('public.venue_nick_clashes_shown(uuid,uuid,text)'), 'execute'), true)
   and not coalesce(has_function_privilege('anon', to_regprocedure('public.venue_nick_clashes_shown(uuid,uuid,text)'), 'execute'), true), 'p0 · la función auxiliar está cerrada a anon y authenticated');
select pg_temp.enter(4), pg_temp.enter(5);
-- 1 · A en modo nombre
select pg_temp.t_ok(pg_temp.b('carlos perez') = 'nickname_taken', '1a · «carlos perez»', pg_temp.b('carlos perez'));
select pg_temp.t_ok(pg_temp.b('CARLOS-PÉREZ') = 'nickname_taken', '1b · «CARLOS-PÉREZ»', pg_temp.b('CARLOS-PÉREZ'));
select pg_temp.t_ok(pg_temp.b('carlosp') = 'nickname_taken', '1c · «carlosp» (su usuario)', pg_temp.b('carlosp'));
-- 2 · A con apodo: no se desenmascara
select pg_temp.t_ok(pg_temp.setn(5, 'nickname', 'Lobo') = 'OK Lobo', '2a · A elige «Lobo»');
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '2b · B con el nombre real de A: aceptado', pg_temp.b('Carlos Pérez'));
select pg_temp.t_ok(pg_temp.b('carlosp') = 'OK carlosp', '2c · y con su usuario: aceptado', pg_temp.b('carlosp'));
select pg_temp.t_ok(pg_temp.b('lobo') = 'nickname_taken', '2d · «lobo» (regla de la 301)', pg_temp.b('lobo'));
-- 3 · A en modo usuario
select pg_temp.t_ok(pg_temp.setn(5, 'username') = 'OK @carlosp', '3a · A en modo usuario');
select pg_temp.t_ok(pg_temp.b('carlosp') = 'nickname_taken', '3b · «carlosp»', pg_temp.b('carlosp'));
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '3c · «Carlos Pérez»: aceptado', pg_temp.b('Carlos Pérez'));
select pg_temp.forget(5);
-- 4 · ocultos: no sirve de detector
set local session_replication_role = replica; update public.users set is_incognito = true where id = pg_temp.uid(5); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4a · A en incógnito', pg_temp.b('Carlos Pérez'));
set local session_replication_role = replica;
update public.users set is_incognito = false where id = pg_temp.uid(5);
insert into public.blocks (blocker_id, blocked_id) values (pg_temp.uid(5), pg_temp.uid(4));
set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4b · A bloqueó a B', pg_temp.b('Carlos Pérez'));
delete from public.blocks where blocker_id = pg_temp.uid(5);
set local session_replication_role = replica; insert into public.blocks (blocker_id, blocked_id) values (pg_temp.uid(4), pg_temp.uid(5)); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4c · B bloqueó a A', pg_temp.b('Carlos Pérez'));
delete from public.blocks where blocker_id = pg_temp.uid(4);
set local session_replication_role = replica; update public.users set suspended_until = now() + interval '1 day' where id = pg_temp.uid(5); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4d · A suspendido', pg_temp.b('Carlos Pérez'));
set local session_replication_role = replica;
update public.users set suspended_until = null where id = pg_temp.uid(5);
insert into public.bans (user_id, business_id) values (pg_temp.uid(5), pg_temp.biz());
set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4e · A expulsado del local', pg_temp.b('Carlos Pérez'));
delete from public.bans where user_id = pg_temp.uid(5);
set local session_replication_role = replica; insert into public.bans (user_id, room_id) values (pg_temp.uid(5), pg_temp.i(102)); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4f · A expulsado de una sala', pg_temp.b('Carlos Pérez'));
delete from public.bans where user_id = pg_temp.uid(5);
set local session_replication_role = replica; insert into public.review_group_members (user_id, kind, status) select pg_temp.uid(5), m.kind, 'active' from (select 'qa' as kind) m; set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '4g · A revisor fuera de un local de revisión', pg_temp.b('Carlos Pérez'));
delete from public.review_group_members where user_id = pg_temp.uid(5);
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'nickname_taken', '4h · quitados los ocultos vuelve a contar', pg_temp.b('Carlos Pérez'));
-- 5 · nombre oculto antiguo
set local session_replication_role = replica; update public.users set privacy_settings = '{"showNameInVenueGallery":false}' where id = pg_temp.uid(5); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '5 · A con el nombre oculto antiguo', pg_temp.b('Carlos Pérez'));
set local session_replication_role = replica; update public.users set privacy_settings = '{}' where id = pg_temp.uid(5); set local session_replication_role = origin;
-- 6 · personal y dueño que no están
select pg_temp.t_ok(pg_temp.b('marta ruiz') = 'nickname_taken', '6a · empleado ausente', pg_temp.b('marta ruiz'));
select pg_temp.t_ok(pg_temp.b('Olga Dueña') = 'nickname_taken', '6b · dueño ausente', pg_temp.b('Olga Dueña'));
-- 7 · el propio nombre
select pg_temp.t_ok(pg_temp.b('Beatriz Gómez') = 'OK Beatriz Gómez', '7 · B usa su propio nombre', pg_temp.b('Beatriz Gómez'));
-- claves de menos de 2 caracteres
select pg_temp.enter(6);
select pg_temp.t_ok(pg_temp.b('q') = 'OK q', '7b · una sola letra no cuenta', pg_temp.b('q'));
-- con presencia pero SIN acceso (la lista no le enseña nada) tampoco puede averiguarlo
create function pg_temp.sees(p_user int) returns int language plpgsql as $$
declare v int;
begin perform pg_temp.as_user(pg_temp.uid(p_user)); select count(*) into v from public.room_present_people(pg_temp.i(101)); perform pg_temp.as_service(); return v; end $$;
set local session_replication_role = replica; insert into public.bans (user_id, business_id) values (pg_temp.uid(4), pg_temp.biz()); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.sees(4) = 0 and pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '7d · B expulsado del local (con presencia): no puede sondear', pg_temp.sees(4) || ' ' || pg_temp.b('Carlos Pérez'));
delete from public.bans where user_id = pg_temp.uid(4);
set local session_replication_role = replica; update public.rooms set is_password_protected = true where id in (pg_temp.i(101), pg_temp.i(102)); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.sees(4) = 0 and pg_temp.b('Carlos Pérez') = 'OK Carlos Pérez', '7e · B sin la contraseña de la sala: no puede sondear', pg_temp.sees(4) || ' ' || pg_temp.b('Carlos Pérez'));
set local session_replication_role = replica; update public.rooms set is_password_protected = false where id in (pg_temp.i(101), pg_temp.i(102)); set local session_replication_role = origin;
select pg_temp.t_ok(pg_temp.b('Carlos Pérez') = 'nickname_taken', '7f · con acceso vuelve a contar', pg_temp.b('Carlos Pérez'));

-- quien está fuera del local no puede averiguar quién está dentro
select pg_temp.forget(4), pg_temp.leave_(4);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Carlos Pérez') = 'OK Carlos Pérez', '7c · B fuera del local: se acepta (no es un detector de presencia)', pg_temp.mine(4)::text);
-- 8 · al entrar con ese apodo guardado y A ya dentro
select pg_temp.enter(4);
select pg_temp.t_ok((pg_temp.mine(4)->>'clash')::boolean and pg_temp.mine(4)->>'display_name' = 'Beatriz Gómez'
   and not (select nickname_active from public.venue_identities where user_id = pg_temp.uid(4)), '8 · al entrar: apodo desactivado y aviso de choque', pg_temp.mine(4)::text);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Carlos Pérez') = 'nickname_taken', '8b · y ya dentro no puede repetirlo');
-- quien tiene el apodo desactivado se ve con su nombre: ese nombre cuenta
select pg_temp.t_ok(pg_temp.setn(6, 'nickname', 'beatriz gomez') = 'nickname_taken', '8c · el nombre de quien está en choque también cuenta', pg_temp.setn(6, 'nickname', 'beatriz gomez'));
-- caso inverso: no se desactiva nada a quien ya estaba
select pg_temp.forget(4), pg_temp.forget(6), pg_temp.leave_(5);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Carlos Pérez') = 'OK Carlos Pérez', '9a · B lo elige cuando A no está');
select pg_temp.enter(5);
select pg_temp.t_ok(not (pg_temp.mine(4)->>'clash')::boolean, '9b · caso inverso (limitación): entra A y a B no se le quita', pg_temp.mine(4)::text);
-- E4-ter · «Listo» sin cambios: a quien ya se le ve con ese apodo no se le vuelve a comparar con los nombres
create function pg_temp.old_change(p_user int) returns void language sql as $$
  update public.venue_identities set nickname_changed_at = now() - interval '11 minutes' where user_id = pg_temp.uid(p_user) $$;
create function pg_temp.active(p_user int) returns boolean language sql as $$
  select nickname_active from public.venue_identities where user_id = pg_temp.uid(p_user) $$;
set local session_replication_role = replica; update public.users set display_name = 'Lobo', username = 'ana_t' where id = pg_temp.uid(5); set local session_replication_role = origin;
select pg_temp.leave_(5), pg_temp.forget(4), pg_temp.forget(5);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Lobo') = 'OK Lobo', '11a · B dentro, con «Lobo» activo');
select pg_temp.enter(5);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Lobo') = 'OK Lobo' and pg_temp.active(4), '11b · caso inverso: «Listo» sin cambios se acepta', pg_temp.setn(4, 'nickname', 'Lobo'));
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', null) = 'OK Lobo' and pg_temp.active(4), '12 · igual sin mandar apodo', pg_temp.setn(4, 'nickname', null));
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', '  Lobo ') = 'OK Lobo', '12b · espacios de más: el texto guardado no cambia', pg_temp.setn(4, 'nickname', '  Lobo '));
select pg_temp.old_change(4);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'LOBO ') = 'nickname_taken', '13 · «LOBO »: el texto cambia, se compara', pg_temp.setn(4, 'nickname', 'LOBO '));
select pg_temp.t_ok((pg_temp.mine(4)->>'display_name') = 'Lobo' and pg_temp.active(4), '13b · y B se queda como estaba', pg_temp.mine(4)::text);
-- choque pendiente
select pg_temp.leave_(4);
select pg_temp.enter(4);
select pg_temp.t_ok(not pg_temp.active(4), '14a · B vuelve a entrar y queda en choque');
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Lobo') = 'nickname_taken', '14b · reenviar el mismo apodo no lo reactiva', pg_temp.setn(4, 'nickname', 'Lobo'));
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', null) = 'nickname_taken' and not pg_temp.active(4), '14c · tampoco sin mandarlo', pg_temp.setn(4, 'nickname', null));
-- venía de modo nombre con el apodo guardado
select pg_temp.leave_(5), pg_temp.forget(4);
select pg_temp.setn(4, 'nickname', 'Lobo'), pg_temp.setn(4, 'name');
select pg_temp.enter(5);
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', 'Lobo') = 'nickname_taken', '15a · de modo nombre a apodo sin cambiarlo: se compara', pg_temp.setn(4, 'nickname', 'Lobo'));
select pg_temp.t_ok(pg_temp.setn(4, 'nickname', null) = 'nickname_taken' and (pg_temp.mine(4)->>'mode') = 'name', '15b · tampoco sin mandarlo', pg_temp.mine(4)::text);
SQL
echo "-- rollback"
cat "$R"
cat <<'SQL'
select pg_temp.t_ok(pg_temp.fn_md5('public.set_venue_identity(uuid,text,text)') = '64b19b345f51e1dbe823969eaa393da0'
  and pg_temp.fn_md5('public.venue_identity_on_entry()') = '6125d9945cbd65e9c31d98a5cdd05a6f'
  and to_regprocedure('public.venue_nick_clashes_shown(uuid,uuid,text)') is null, '10a · el rollback deja las dos funciones con el md5 de la 301 y quita la auxiliar',
  pg_temp.fn_md5('public.set_venue_identity(uuid,text,text)') || ' ' || pg_temp.fn_md5('public.venue_identity_on_entry()'));
SQL
cat "$M"
cat <<'SQL'
select pg_temp.t_ok(to_regprocedure('public.venue_nick_clashes_shown(uuid,uuid,text)') is not null, '10b · 302 otra vez');
select case when ok then 'PASS' else 'FAIL' end || '  ' || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end from t_results;
select 'RESULT: ' || count(*) filter (where ok) || ' PASS, ' || count(*) filter (where ok is not true) || ' FAIL' from t_results;
rollback;
SQL
} > "$TMP"
OUT=$(docker exec -i "$C" psql -U postgres -At -q -f - < "$TMP" 2>&1)
rm -f "$TMP"
grep -E '^(PASS|FAIL|RESULT)|ERROR' <<<"$OUT"
grep -q '^RESULT: [0-9]* PASS, 0 FAIL' <<<"$OUT"
