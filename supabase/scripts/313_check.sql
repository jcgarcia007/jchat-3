-- E6m · 313: precheck y comprobación (solo lectura).
-- ANTES: md5 de partida 8232f0009fbca315fea02da71365c12c.
select proname, md5(prosrc) from pg_proc where proname = 'may_delete_original';
-- Exposición: copias pendientes de reportes sin persona reportada cuyo archivo es de una cuenta que sigue viva (esperado 0).
select count(*) as copias_pendientes_expuestas
  from public.evidence_copy_queue q join public.reports r on r.id = q.report_id
 where r.reported_user_id is null
   and exists (select 1 from public.users u where u.id::text = split_part(q.path, '/', case q.bucket when 'dm-media' then 2 when 'voice-notes' then 3 else 1 end));
-- DESPUÉS: debe dar t
select 'sin persona reportada y dueño vivo: no' as comprobacion,
       coalesce((select private.may_delete_original(null, 'profile-media', u.id::text || '/x') is false from public.users u limit 1), true) as ok;
select 'md5' as comprobacion, proname, md5(prosrc) from pg_proc where proname = 'may_delete_original';
