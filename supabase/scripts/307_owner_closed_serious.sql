-- SOLO LECTURA. Reportes graves (o contra el dueño, o creados por él) que un dueño de local cerró antes de la regla de la 307. No se reabren.
-- Los cierres del local llevan resolution nula (match_resolve_report / match_kick antiguos) o 'venue_owner_*'; los del equipo siempre llevan otra.
select r.content_type, lower(split_part(coalesce(r.reason, ''), ':', 1)) as reason, r.status,
       (r.reported_user_id = b.owner_id) is true as against_owner, (r.reporter_id = b.owner_id) is true as by_owner, count(*)
  from public.reports r
  join public.businesses b on b.id = r.business_id
 where r.status in ('resolved', 'dismissed')
   and (r.resolution is null or r.resolution like 'venue\_owner\_%')
   and (lower(split_part(coalesce(r.reason, ''), ':', 1)) in ('child_safety', 'minor', 'sexual_content', 'explicit')
        or r.reported_user_id = b.owner_id or r.reporter_id = b.owner_id)
 group by 1, 2, 3, 4, 5
 order by 1, 2;
