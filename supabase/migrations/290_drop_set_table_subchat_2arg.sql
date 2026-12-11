-- 290: quitar la versión de 2 argumentos de public.set_table_subchat.
-- Por qué: producción (y 245_baseline.sql, ~6474 y ~6518) tiene DOS versiones: (p_table_id uuid, p_enable boolean) y
--   (p_table_id uuid, p_enable boolean, p_base_name text DEFAULT NULL). El panel (web/app/dashboard/tables/page.tsx) llama por PostgREST con
--   dos argumentos con nombre; PostgREST no puede elegir entre las dos (PGRST203) y la mesa se queda sin subchat.
-- Qué: se conserva la de 3 argumentos (nombra la sala con la etiqueta tal cual) y se borra la de 2. No cambia el cuerpo ni los permisos de la que
--   queda, y no toca datos. Idempotente (DROP ... IF EXISTS, sin CASCADE). Rollback: supabase/rollbacks/290_drop_set_table_subchat_2arg_rollback.sql
--   (volver atrás reintroduce el fallo). Prueba local: supabase/scripts/290_check.sql.

do $$
begin
  -- Seguridad: si no existe la de 3 argumentos, NO se borra la de 2 (el sistema se quedaría sin ninguna).
  if to_regprocedure('public.set_table_subchat(uuid, boolean, text)') is null then
    raise exception 'MIGRATION_290_ABORT: falta public.set_table_subchat(uuid, boolean, text); no se borra la versión de 2 argumentos para no dejar el sistema sin ninguna';
  end if;
end $$;

drop function if exists public.set_table_subchat(uuid, boolean);

do $$
declare
  v_n int;
begin
  select count(*) into v_n
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname = 'set_table_subchat';
  if v_n <> 1 then
    raise exception 'MIGRATION_290_VERIFY: debe quedar exactamente 1 set_table_subchat en public y hay %', v_n;
  end if;
  if not has_function_privilege('authenticated', 'public.set_table_subchat(uuid, boolean, text)', 'execute') then
    raise exception 'MIGRATION_290_VERIFY: authenticated ya no puede ejecutar set_table_subchat(uuid, boolean, text)';
  end if;
end $$;
