# Kit del revisor — pasos para Juan Carlos (en orden)

> **ACTUALIZADO en la Fase D (modo revisión).** El flujo vigente es la sección **A0**; las secciones A–D de abajo describen el seed antiguo (`demo_venue_seed.sql`, local "JChat Demo" de Cupertino) y se conservan solo como historial.

## A0. Flujo vigente (víspera del envío): modo revisión + `review_seed.sql`

**Revisado el 2026-12-07** contra las migraciones 262 y 280–288 y el build 20 (`53c45c94`). Prueba local: `bash supabase/scripts/test_review_seed_local.sh` (aplica 258…288, reproduce el estado de producción del 7-dic, ejecuta el seed dos veces y recorre lo que prometen las notas con las mismas funciones que usa la app). Todo lo de abajo se ejecuta en producción **por Planning/Juan**; Claude solo prepara los scripts.

Cuentas: **1 (dueña) = `@jchatreview`** (dueña de JChat Demo Lounge, slug `jchat-demo-lounge-y7of`), **2 (cliente) = `@jchatreview2`**. Contraseñas y PIN: solo en tu archivo local, nunca en el repositorio ni en capturas.

### Paso 0. Comprobaciones previas (solo lectura)
```sql
select slug, status, pos_payment_mode from public.businesses where slug = 'jchat-demo-lounge-y7of';
select u.username, g.kind, g.status from public.review_group_members g join public.users u on u.id = g.user_id order by 1;
select enabled_until from public.review_mode;
select id, username from public.users where username in ('demo_alex','demo_sam','demo_jordan','demo_riley') order by username;
select id, user_id, path, status from public.match_photos where path like 'demo/review-seed/%' order by path;
select platform_payments_enabled();
```
Los cuatro ids de `demo_*` deben ser `d4000000-0000-4000-8000-000000000301` … `…304` y los de las fotos `d4000000-0000-4000-8000-000000000601` … `…604`: si son otros, **no ejecutes el seed** (chocaría con el nombre de usuario ya existente) y avisa.

### Paso 1. Subir las 5 fotos
Supabase → Storage → bucket **match-photos** (privado) → crea la carpeta `demo/review-seed` y sube, desde `supabase/scripts/review-seed-avatars/`, con **estas rutas exactas**:

| Archivo | Ruta en el bucket |
|---|---|
| `demo-1.png` | `demo/review-seed/demo-1.png` |
| `demo-2.png` | `demo/review-seed/demo-2.png` |
| `demo-3.png` | `demo/review-seed/demo-3.png` |
| `demo-4.png` | `demo/review-seed/demo-4.png` |
| `demo-reviewer.png` | `demo/review-seed/demo-reviewer.png` |

Súbelas desde el panel de Storage (clave de servicio). **No** las subas con una sesión de la app ni con la clave anónima: desde la 281 Storage rechaza subir a una ruta que ya tiene fila en `match_photos` (y las filas de las cuatro personas ya existen). Comprueba: `select name from storage.objects where bucket_id = 'match-photos' and name like 'demo/review-seed/%' order by 1;` → 5 filas.
Si falta un archivo, el mazo de Match **no falla**: esa carta sale con la silueta gris de persona (el cliente descarta la URL firmada que no se puede crear). La foto de `@jchatreview2` solo la ve él en su propia pantalla de perfil: con una silueta gris es normal (la política de Storage solo deja leer fotos de otras personas con Match activo en el mismo local); el mazo se abre igual porque comprueba que la fila exista y esté aprobada.

### Paso 2. Ejecutar el seed
Ejecuta `supabase/scripts/review_seed.sql` entero por MCP. Es idempotente: se detiene sin escribir nada si falta alguna de las 5 cuentas. Renueva: presencias (14 días) y presencia de Match de las 4 personas, las 2 ofertas (30 días) y los 3 mensajes (`created_at` = ahora menos 40/22/9 min). Deja a `@jchatreview2` con perfil de Match completo (foto aprobada + 2 intereses). Comprueba:
```sql
select count(*) from public.room_geo_presence where user_id::text like 'd4000000-%' and expires_at > now() + interval '13 days';
select count(*) from public.offers where id::text like 'd4000000-%' and is_active and expires_at > now() + interval '29 days';
select count(*) from public.messages where id::text like 'd4000000-%' and created_at > now() - interval '24 hours';
select count(*) from public.match_photos where id::text like 'd4000000-%' and status = 'approved';
```
Esperado: 4, 2, 3, 5. Los 3 mensajes **duran 24 h desde esta ejecución** (el chat borra lo de más de 24 h; repetir el seed los vuelve a crear). Las filas del grupo que escribe el seed no dejan registro en `security_logs` (solo el botón del panel lo deja).

### Paso 3. Decidir el modo de cobro del Demo Lounge
Con el local en `stripe`, cobrar en Modo Trabajo muestra «Card reader not available in this version» (el lector no está en el binario) y la frase de las notas «staff record cash or external-card payments» es **falsa**. Dos salidas:
- **(a) Recomendada:** pasar el local a `external` con el bloque opcional del final de `review_seed.sql` (quita las marcas `/* */`), o directamente:
```sql
update public.businesses set pos_payment_mode = 'external' where slug = 'jchat-demo-lounge-y7of';
```
Con `external`, el camarero ve «Cash» y «Card (external terminal)» («Efectivo» y «Tarjeta (terminal externa)» en español) y la función `pos_apply_external_payment` registra el cobro (no usa Stripe y no depende del interruptor de pagos). Para volver:
```sql
update public.businesses set pos_payment_mode = 'stripe' where slug = 'jchat-demo-lounge-y7of';
```
- **(b)** dejar `stripe` y cambiar en las dos notas (Apple y Google) la frase por: «Tables, orders and kitchen display. No card reader, Tap to Pay or card-link/QR charging in this build; payments are collected at the counter.» (la nota de Apple queda en 3.832 caracteres con credenciales de 60).

### Paso 4. Encender el modo de revisión
`/super-admin/review-mode` → **Activar 30 días** (la víspera del envío; queda en el registro). Comprueba la página: cuentas del grupo, local activo, fecha de vencimiento.

### Paso 5. Recorrido de comprobación (tú, con `@jchatreview2`, desde fuera de Florida; iPhone y Android)
1. **Mapa / Cercanos**: JChat Demo Lounge aparece aunque estés lejos y con la ubicación denegada; el número de personas en el pin es **4** (las ficticias).
2. **Entrar al chat** (también con la ubicación denegada): la fila de personas muestra **5**: tú primero y las 4 ficticias (Alex D., Sam R., Jordan K., Riley M.). El número del pin y de la tarjeta pasa a **5**. Si cierras la app más de 10 minutos, al volver el servidor te vuelve a dejar entrar solo.
3. **Mensajes**: 3 mensajes (Welcome…, lemonade…, Truth or Dare…). Envía uno tuyo; mantén pulsado para **Reportar** / **Bloquear**.
4. **+ → Games → Match**: el mazo abre directo con **4 personas** y su foto (silueta). **Truth or Dare**: la primera vez sale la pantalla de reglas (aceptar); luego elige una categoría: la carta se publica en el chat (30 minutos; otra solo cada cierto tiempo).
5. **Menú** (6 productos) → añadir uno → pago: aviso «This venue doesn't accept in-app payments yet…» con **Pagar** desactivado; **Offers**: 2 ofertas.
6. **Reportar y bloquear** a una persona ficticia (desde un mensaje, desde su perfil, desde Match): funciona (la 282 exige relación real: en el mazo la hay; límite 20 reportes al día por cuenta, no te afecta). Bloquear quita a la persona de la fila y del mazo.
7. **Modo Trabajo con `@jchatreview`**: Ajustes → Modo Trabajo → JChat Demo Lounge → teclea el PIN. El PIN se guarda cifrado (bcrypt) en `pos_pins` por (persona, local) y lo comprueba `pos_verify_pin`: **cinco fallos seguidos bloquean 15 minutos**. Sin leerlo: `select failed_attempts, locked_until, updated_at from public.pos_pins where business_id = (select id from public.businesses where slug = 'jchat-demo-lounge-y7of') and user_id = (select id from public.users where username = 'jchatreview');` debe dar una fila con 0 y `locked_until` vacío; la prueba real es teclearlo en el teléfono. Para desbloquear: `update public.pos_pins set failed_attempts = 0, locked_until = null where business_id = … and user_id = …;`. Para cambiarlo: desde la propia app (el dueño lo define en Modo Trabajo).
8. Sal de todo con `@jchatreview2`. **No uses `@jchatreview` para borrar la cuenta** (cerraría el local).

### Paso 6. Si la revisión dura más de 14 días (o más de 24 h para los mensajes)
- **Modo revisión**: vence a los 30 días; pulsa **Activar 30 días** otra vez.
- **Presencias** (14 días) y **ofertas** (30 días): vuelve a ejecutar `review_seed.sql`.
- **Mensajes** (24 h): el chat los borra pasadas 24 h; si la revisión puede empezar tarde, vuelve a ejecutar el seed la mañana del envío. Un chat sin los 3 mensajes no es un fallo: el revisor escribe el suyo.
- **Match**: las 4 personas desaparecen del mazo cuando vence su presencia (14 días; un barrido cada 2 minutos borra la presencia vencida y sus datos de Match): el seed la repone.

### Paso 7. Si el revisor borra la cuenta 2 (las notas se lo piden como último paso)
Pasa esto: la cuenta, su perfil, su foto (fila) y su pertenencia al grupo desaparecen (cascada); `@jchatreview`, las 4 personas, el local y el grupo se quedan; las 5 fotos de Storage se quedan (están en `demo/…`, no en una carpeta de usuario, y el borrado solo purga la carpeta de cada persona); la dirección de correo queda libre. Para repetir una revisión:
1. Regístrala de nuevo en la app (mismo correo, **usuario `jchatreview2`**), términos y fecha de nacimiento 21+.
2. Ejecuta otra vez `review_seed.sql` (la vuelve a meter en el grupo como `reviewer` y le deja el perfil de Match completo). Si la cuenta no existe, el seed se detiene sin escribir nada.
3. Comprueba con el recorrido del paso 5.
El seed no se rompe por el borrado; lo que no se recupera es nada del revisor (mensajes, reportes que haya enviado: estos se quedan en la cola de moderación).

### Paso 8. Al terminar
Apaga el interruptor (`/super-admin/review-mode`). Si no quieres dejar los datos: `supabase/scripts/review_unseed.sql` (borra solo lo sembrado; deja cuentas reales y su pertenencia al grupo; las fotos de Storage se borran a mano). Si pasaste el local a `external`, vuelve a `stripe` (paso 3).

---

Todo lo de las secciones A–D (seed antiguo) está **sin aplicar**. Nada toca producción hasta que tú lo ejecutes.

## A. Antes de enviar a revisión

1. **Cuenta del revisor.** Crea una cuenta normal desde la app (correo + contraseña propios, por ejemplo `appreview@…` que tú controles). Copia su `user_id` (Supabase → Authentication → Users). No guardes la contraseña en el repositorio.
2. **Cuenta de pagos de PRUEBA para el local (solo si algún día se encienden los pagos).** Con `payments_enabled = false`, la versión vigente, no hace falta: no hay cobro con tarjeta en la app. Si se encendieran, haría falta una cuenta Connect de prueba (`acct_…`).
3. **Ejecuta el seed** (`supabase/scripts/demo_venue_seed.sql`) por MCP **después de revisarlo**:
   - sustituye `:reviewer_user_id` por el `user_id` del paso 1 (entre comillas simples);
   - sustituye `:stripe_test_account_id` por el `acct_…` del paso 2 (o déjalo como está si aún no lo tienes);
   - el seed es idempotente y **renueva los 14 días de presencia**: vuelve a ejecutarlo la víspera del envío y si la revisión se alarga más de 14 días.
4. **Confirma la edad de la cuenta del revisor** entrando una vez con ella (el aviso pide la fecha de nacimiento) y acepta los términos.
5. **Prueba tú mismo con esa cuenta** (iPhone y Android, con el build de producción/TestFlight): abrir `https://jchat-demo.jchat.cloud`, entrar al chat, ver los 8 mensajes, llegar al pago de un pedido (con los pagos apagados: aviso «puedes pedir en el mostrador» y Pagar desactivado), abrir Match y Verdad o Reto, reportar y bloquear, borrar una cuenta de prueba (no la del revisor).
6. Pega `notas-revisor-apple.md` / `notas-revisor-google.md` (rellena correo y contraseña) en las consolas. El correo de soporte que aparece es `safety@jchat.cloud`.
7. App Store Connect → App Privacy y Play Console → Data safety: copia las tablas de `docs/store-listing/app-privacy-labels.md` y `google-data-safety.md`.

## B. Lo que no he podido comprobar en pantalla (verifica en el dispositivo)

Las notas afirman rutas de la interfaz que leí en el código, pero **no ejecuté la app**:
- que "JChat Demo" salga en la pestaña **Cercanos** (si no, el enlace `https://jchat-demo.jchat.cloud` es la vía principal);
- **+ → Games** para Match y Verdad o Reto, y que ambos muestren cartas/perfiles con las 4 personas de demo (el seed activa los juegos y da presencia a todos; el mazo de Match puede salir vacío si exige fotos aprobadas, que el seed no crea);
- **Ajustes → Privacidad → Usuarios bloqueados** (la rama `fix/store-blockers` ya está fusionada en `main`; falta confirmar que el build enviado la incluye);
- que con los pagos apagados el pedido llega a la pantalla de pago con el aviso y Pagar desactivado (leído en el código, no ejecutado).

## C. Después de la revisión

- Ejecuta `supabase/scripts/demo_venue_teardown.sql` si no quieres dejar el local de demo (no toca la cuenta del revisor; devuélvele el plan a mano si hace falta).
- Si Apple/Google piden otra pasada, vuelve a ejecutar el seed (renueva la presencia).

## D. Seguridad del kit

- El local de demo tiene presencia "falsa" de 14 días solo para el revisor y las 4 personas ficticias (`users.is_test = true`). No hay datos de personas reales. Los correos de las personas son `@jchat-demo.invalid` y no tienen contraseña.
- El seed cambia el plan del revisor a `business` (necesario para ser dueña de un local). No cambia nada más de su cuenta.
