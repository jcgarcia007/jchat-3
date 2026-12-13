-- Rollback de la 299: quita las funciones y la tabla de vistas (solo guardaba qué sala estaba abierta en ese momento).
drop function if exists public.room_people_tables(uuid);
drop function if exists public.touch_room_view(uuid);
drop function if exists public.clear_room_view();
drop table if exists public.venue_room_views;
