-- 291 DESTRUCTIVO (aparte, lo aplica Juan en el SQL Editor SOLO si hace falta quitar lo creado por la 291).
-- Aplicar ANTES el rollback (291_people_gallery_privacy_table_seat_rollback.sql): room_present_users delega en room_present_people.
-- Borra todas las filas de venue_table_seats.
drop function if exists public.set_my_table(text);
drop function if exists public.clear_my_table(uuid);
drop function if exists public.room_present_people(uuid);
drop table if exists public.venue_table_seats;
