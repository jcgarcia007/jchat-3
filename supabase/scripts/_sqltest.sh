# Utilidad de las pruebas SQL locales de E6l (se carga con «source»): una transacción con ROLLBACK contra el contenedor local; los resultados salen
# como NOTICE para que un «rollback to savepoint» no los borre.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"
[ -S "$HOME/.docker/run/docker.sock" ] && export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.docker/run/docker.sock}"
C="${SQL_TEST_CONTAINER:-supabase_db_jchat-local}"
case "$C" in *local*) ;; *) echo "REFUSING: container $C is not a local one"; exit 2 ;; esac
docker inspect "$C" >/dev/null 2>&1 || { echo "local database is not running (bash loadtest/local-up.sh)"; exit 2; }

sql_prelude() {
cat <<'SQL'
\set ON_ERROR_STOP on
begin;
create function pg_temp.chk(c boolean, n text) returns void language plpgsql as $$ begin raise notice 'RESULT|%|%', case when coalesce(c, false) then 'ok' else 'FAIL' end, n; end $$;
-- ejecuta una sentencia y devuelve 'ok' o «SQLSTATE mensaje»; lo que escribió se deshace si falla
create function pg_temp.try(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlstate || ' ' || sqlerrm; end $$;
create function pg_temp.expect(q text, want text, n text) returns void language plpgsql as $$
declare got text := pg_temp.try(q);
begin perform pg_temp.chk(got = want or (want <> 'ok' and got like want || '%'), n || case when got = want or (want <> 'ok' and got like want || '%') then '' else ' [' || got || ']' end); end $$;
grant execute on function pg_temp.chk(boolean, text), pg_temp.try(text), pg_temp.expect(text, text, text) to anon, authenticated, service_role;
SQL
}

# run_sql <archivo>: ejecuta, imprime fallos y el recuento; sale con 1 si algo falla
run_sql() {
  local out; out=$(docker exec -i "$C" psql -U postgres -d postgres -At < "$1" 2>&1 | sed -e 's/^.*NOTICE:  RESULT|/RESULT|/')
  echo "$out" | grep -E -A3 "ERROR|FATAL" | head -20
  echo "$out" | grep -o 'MEDIDA|.*' | sed -e 's/^MEDIDA|/  medida: /'
  echo "$out" | grep '^MD5|' | sed -e 's/^MD5|/  md5: /'
  echo "$out" | grep '^RESULT|FAIL|' | sed -e 's/^RESULT|FAIL|/  ✗ /' | head -50
  [ "${VERBOSE:-0}" = 1 ] && echo "$out" | grep '^RESULT|ok|' | sed -e 's/^RESULT|ok|/  ✓ /'
  local n f e
  n=$(echo "$out" | grep -c '^RESULT|ok|'); f=$(echo "$out" | grep -c '^RESULT|FAIL|'); e=$(echo "$out" | grep -c '^ERROR\|^psql.*ERROR')
  echo "$n ok, $f failed, $e errors"
  [ "$f" = 0 ] && [ "$e" = 0 ] && [ "$n" -gt 0 ] && echo "ALL OK" || { echo "FAILED"; return 1; }
}
