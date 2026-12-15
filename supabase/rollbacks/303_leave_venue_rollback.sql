-- Vuelta atrás de la 303: quita la función. La app nueva vuelve a salir como antes (la presencia caduca sola).
drop function if exists public.leave_venue(uuid);
