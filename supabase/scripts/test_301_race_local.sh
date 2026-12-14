#!/usr/bin/env bash
# Carrera REAL con dos conexiones (la 301 ya aplicada en la base local): dos personas presentes piden el mismo apodo a la vez y
# solo una se lo queda; dos ausentes con el mismo apodo entran a la vez y solo una lo conserva. Siembra y BORRA lo suyo.
#   bash supabase/scripts/test_301_race_local.sh
set -u
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
q() { docker exec -i "$C" psql -U postgres -At -q -v ON_ERROR_STOP=1 -c "$1"; }
B=e3019999-0000-4000-8000-0000000000a0; RM=e3019999-0000-4000-8000-000000000101
A1=e3019999-0000-4000-8000-000000000001; A2=e3019999-0000-4000-8000-000000000002
cleanup() {
  q "delete from public.room_geo_presence where room_id='$RM'; delete from public.venue_identities where business_id='$B';
     delete from public.rooms where business_id='$B'; delete from public.businesses where id='$B'; delete from auth.users where id in ('$A1','$A2');" >/dev/null 2>&1
}
trap cleanup EXIT; cleanup
q "insert into auth.users (id, instance_id, aud, role, email) values ('$A1','00000000-0000-0000-0000-000000000000','authenticated','authenticated','race1@example.invalid'),('$A2','00000000-0000-0000-0000-000000000000','authenticated','authenticated','race2@example.invalid');
   insert into public.users (id, username) values ('$A1','race301a'),('$A2','race301b') on conflict (id) do nothing;
   set session_replication_role = replica;
   insert into public.businesses (id, owner_id, name, slug, lat, lng) values ('$B','$A1','Race 301','race-301',40,-74);
   set session_replication_role = origin;
   insert into public.rooms (id, business_id, name, is_main) values ('$RM','$B','Main',true);" >/dev/null || { echo "seed failed"; exit 1; }
enter() { q "insert into public.room_geo_presence (room_id,user_id,expires_at) values ('$RM','$1',now()+interval '10 minutes') on conflict (room_id,user_id) do update set expires_at=excluded.expires_at;"; }
# set como usuario, manteniendo la transacción abierta un segundo para que la otra llegue al candado
pick() { q "begin; select set_config('request.jwt.claims', '{\"sub\":\"$1\"}', true), set_config('request.jwt.claim.sub','$1',true); select public.set_venue_identity('$B','nickname','Gemelo')->>'display_name'; select pg_sleep(1); commit;" 2>&1 | grep -oE "nickname_taken|Gemelo" | head -1; }
fails=0; check() { if [ "$1" = "$2" ]; then echo "PASS  $3"; else echo "FAIL  $3  [$1]"; fails=$((fails+1)); fi; }
enter $A1; enter $A2
O1=$(mktemp); O2=$(mktemp); pick $A1 >"$O1" & pick $A2 >"$O2" & wait
check "$(cat "$O1" "$O2" | sort | tr '\n' ' ')" "Gemelo nickname_taken " "guardar a la vez: una se lo queda y la otra recibe «en uso»"
check "$(q "select count(*) from public.venue_identities where business_id='$B' and nickname_active")" "1" "solo una fila con el apodo"
rm -f "$O1" "$O2"
# los dos ausentes con el mismo apodo guardado, entran a la vez
q "delete from public.room_geo_presence where room_id='$RM'; delete from public.venue_identities where business_id='$B';
   insert into public.venue_identities (user_id,business_id,mode,nickname) values ('$A1','$B','nickname','Gemelo'),('$A2','$B','nickname','Gemelo');" >/dev/null
slow() { q "begin; insert into public.room_geo_presence (room_id,user_id,expires_at) values ('$RM','$1',now()+interval '10 minutes'); select pg_sleep(1); commit;" >/dev/null; }
slow $A1 & slow $A2 & wait
check "$(q "select count(*) filter (where nickname_active)||'/'||count(*) from public.venue_identities where business_id='$B'")" "1/2" "entrar a la vez: solo una conserva el apodo"
[ $fails = 0 ] && echo "RESULT: 3 PASS, 0 FAIL" || { echo "RESULT: $fails FAIL"; exit 1; }
