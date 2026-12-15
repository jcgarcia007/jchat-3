-- Vuelta atrás de la 307: quita los límites de frecuencia (triggers, funciones y la tabla de contadores, que solo guarda cuentas de las últimas 48 h).
drop trigger if exists a_rate_limit_minute on public.messages;
drop trigger if exists a_rate_limit_hour on public.messages;
drop trigger if exists a_rate_limit_minute on public.dm_messages;
drop trigger if exists a_rate_limit_hour on public.dm_messages;
drop trigger if exists a_rate_limit_minute on public.comments;
drop trigger if exists a_rate_limit_hour on public.comments;
drop trigger if exists a_rate_limit_minute on public.follows;
drop trigger if exists a_rate_limit_hour on public.follows;
drop trigger if exists a_rate_limit_hour on public.reports;
drop trigger if exists a_rate_limit_day on public.reports;
drop function if exists public.rate_limit_trigger();
drop function if exists public.rate_limit_hit(text, integer, integer);
drop table if exists public.rate_limit_counters;
