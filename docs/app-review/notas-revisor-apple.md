# Notes for Review — Apple App Store (paste into "App Review Information → Notes")

> **Revisado el 2026-12-07 contra las migraciones 280–288 y el build 20 (`53c45c94`): el texto pegable no cambia; solo cambia esta sección «Pendiente». Actualizado para el Lote H · 2026-11-28.** Recorrido contra el código de `release/lote-h` (pagos con interruptor apagado, reportes en 24 h, chat que se borra a las 24 h, sin Bluetooth). Antes de pegar, lee `## Pendiente de Juan` al final.
> Texto pegable (inglés): desde la línea `---` hasta `Thank you…`. Límite del campo: **4.000 caracteres CON las credenciales ya puestas**. Medido con `wc -m` (locale UTF-8; en locale C cuenta bytes y sale 3.854) sustituyendo `<CREDENCIAL_REVISOR_1>` y `<CREDENCIAL_REVISOR_2>` por 60 caracteres cada uno (correo + contraseña) y `<PIN_MODO_TRABAJO>` por 6: resultado: **3.838 caracteres, margen 162**. Si tus credenciales miden más de 60 caracteres cada cuenta, resta el exceso del margen.
> Las credenciales NO están aquí: los marcadores `<CREDENCIAL_REVISOR_1>` (correo / contraseña de @jchatreview), `<CREDENCIAL_REVISOR_2>` (@jchatreview2) y `<PIN_MODO_TRABAJO>` los pone Juan desde su archivo local al pegar en la consola.

---

**What JChat is.** A social app for adults (18+) in the same bar, restaurant or café: join the venue's chat, see its menu, order and (optionally) play Match or Truth or Dare with people there.

**Review mode.** A venue's chat opens only when the phone is inside it. So you can test without travelling, we turned on a **review mode** (expires by itself, 30 days at most): the two accounts below can see and enter the demo venue **"JChat Demo Lounge"** (Florida) from anywhere, even with location off. The server controls it; it applies only to those accounts and that venue, is logged, and the venue is invisible to everyone else, who still need physical presence.

**Demo accounts (no 2-step verification, no SMS)**
- First sign-in: accept the terms and enter a date of birth that makes you 21+ (e.g. 01/01/1990; only the year is kept).
- **Account 1, venue owner** `jchatreview`: `<CREDENCIAL_REVISOR_1>` (e-mail / password). Web dashboard https://jchat.cloud/dashboard and **Settings → Work Mode** → JChat Demo Lounge → PIN `<PIN_MODO_TRABAJO>`.
- **Account 2, customer** `jchatreview2`: `<CREDENCIAL_REVISOR_2>` (e-mail / password). Use it for everything below.

**What to test with account 2**
1. *Chat (first, before ordering):* **Map**/**Nearby** → JChat Demo Lounge → **Enter chat**. Send a message; long-press it to **Report** or **Block**. Chat messages are deleted after 24 hours (pinned ones and ones under report review are kept); the chat says so.
2. *Games:* **+ → Games**. Match: the profile is complete. Truth or Dare: pick a category to publish a card.
3. *Menu and order:* open **Menu** (six items), add one and go to checkout; two demo offers are in **Offers**. **In-app payments are switched off on the server for this release**: the payment screen opens and shows "This venue doesn't accept in-app payments yet. You can order at the counter." with the Pay button disabled. No card form, payment sheet or charge appears; venues collect payment at the counter. Gifts show the same notice.
4. *Direct messages and profiles:* any profile → **Message**; the ⋯ menu has **Report** and **Block**.
5. *Delete account:* **Settings → Delete account** (permanent: use it last, with account 2 only).

**Work Mode (account 1).** Tables, orders and kitchen display; staff record cash or external-card payments. No card reader, Tap to Pay or card-link/QR charging in this build.

**User-generated content (1.2)**
- Report: long-press a message or comment, use the ⋯ menu of a profile, post, direct message or Match profile, or tap Report on a Truth or Dare result. A person reviews reports within 24 hours; content is hidden and accounts suspended when needed.
- Block: same menus and **Settings → Privacy → Blocked users**; blocking removes contact both ways.
- Filters: word filter on chat, comments and DMs; photos in DMs and Match are scanned (SafeSearch).
- Support: https://jchat.cloud/help (**Settings → Help center**), **Settings → Contact us**, safety@jchat.cloud.

**Account deletion (5.1.1(v)).** **Settings → Delete account** removes the account and personal data at once. Also at https://jchat.cloud/account/delete. Venue owners can delete too (the venue closes).

**Payments (3.1.1).** JChat sells no digital content, subscriptions or app features, and takes no payment in the app in this version.

**Alcohol (1.4.3) and age.** Some venues list alcohol. Nothing is shipped; staff serve it and check ID. 21+ items show a notice.

**Other.** Sign in with Apple is offered with Google and e-mail (4.8). Permissions: location while using the app, camera/photos/microphone, notifications; Face ID optional. No Bluetooth, local-network or background modes. No tracking, no ad identifier.

Thank you. Questions: soporte@jchat.cloud (safety: safety@jchat.cloud).

---

## Pendiente de Juan (no pegar)

1. **Pagos: variante (ii) elegida.** El texto ya la lleva (la `<PAGOS>` y la variante (i) con tarjeta 4242 desaparecen). Condiciones para que sea verdad al revisar: (a) migración 279 aplicada y `platform_flags.payments_enabled = false` (valor por defecto; la app lee el RPC `platform_payments_enabled()`), (b) funciones `payments`, `guest-pay`, `guest-tab`, `tab-pay` y `terminal` desplegadas con el cambio del Lote H (responden 503 `PAYMENTS_DISABLED`), (c) build/OTA con el Lote H (pantalla de pago con el aviso y Pagar desactivado; GiftSheet con el mismo aviso). Si activas el interruptor, estas notas dejan de ser ciertas.
2. **Texto en pantalla.** En inglés: "This venue doesn't accept in-app payments yet. You can order at the counter." (`errors:app.PAYMENTS_DISABLED`, `pos.json paymentsNotEnabled`). En español: "Este local todavía no acepta pagos en la app. Puedes pedir en el mostrador." El revisor ve el idioma del teléfono.
3. **Longitud (límite 4.000).** Recuento del texto pegable (de `**What JChat is.**` a `Thank you…`) con 60 caracteres por cuenta y 6 de PIN: 3.838 (margen 162; con los marcadores sin sustituir son 3.774). Cuenta de nuevo después de pegar tus credenciales reales; si pasa de 4.000, recorta "Work Mode" o la línea "Other".
4. **Marcadores:** `<CREDENCIAL_REVISOR_1>` = correo y contraseña de `@jchatreview` (dueña); `<CREDENCIAL_REVISOR_2>` = correo y contraseña de `@jchatreview2`; `<PIN_MODO_TRABAJO>`. Comprueba que el PIN abre Modo Trabajo con `@jchatreview` y que el dashboard web abre con las mismas credenciales.
5. **Orden previo (si no se hizo):** (a) aplicar 262 (hecho), (b) crear `@jchatreview2` (hecho), (c) subir los 5 avatares de `supabase/scripts/review-seed-avatars/` al bucket privado `match-photos`, ruta `demo/review-seed/` (`demo-1..4.png`, `demo-reviewer.png`), (d) ejecutar `supabase/scripts/review_seed.sql` por MCP, (e) en `/super-admin/review-mode` pulsar "Activar 30 días" **la víspera del envío** (si la revisión se alarga, vuelve a pulsarlo), (f) entrar con `@jchatreview2` desde fuera de Florida y recorrer los 5 puntos. El procedimiento completo y comprobado contra las migraciones 280–288 está en `RUNBOOK-revisor.md` (sección A0).
6. **Cobros del Modo Trabajo.** Con el interruptor apagado quedan bloqueados en servidor: `terminal` (`create_payment_intent`, `create_tab_payment_intent`, `charge_split_check`), `tab-pay` (`create_tab_payment_intent`: cobro por QR/enlace), `payments` (`ensure_customer`, `create_payment_intent`, `create_setup_intent`, `gift_hold`), `guest-pay` (`create_guest_payment`) y `guest-tab` (`create_payment`). Siguen abiertos: `quote_order`, pedidos de camarero, `create_tab_payment` (solo prepara el cobro), `mark_paid`/`mark_tab_paid` (verifican un PI existente) y `confirm/cancel_payment`. En la app, `POS_HARDWARE_ENABLED = false` (`constants/posHardware.ts`): el lector y las impresoras no están en el binario. Pago "externo" (efectivo/tarjeta ajena) depende de `pos_payment_mode = 'external'` del local de demo. **Con el local en `stripe` (estado del 7-dic) cobrar en Modo Trabajo muestra «Card reader not available in this version» y la frase «staff record cash or external-card payments» NO es cierta.** Hay que decidir antes de enviar: (a) pasar el Demo Lounge a `external` (bloque opcional al final de `review_seed.sql`; la frase queda cierta) o (b) cambiar esa frase por la alternativa de `RUNBOOK-revisor.md` (paso 3). El texto pegable no cambia con (a); con (b) mide 3.832.
7. **Verdad o Reto:** el seed no crea cartas (catálogo global). En la app solo existe "elegir categoría → publicar una carta"; lo publicado lo ven solo las cuentas del grupo.
8. **Match:** el seed (o `review_seed_reviewer2.sql` solo) deja completo el perfil de la cuenta 2 (foto aprobada `demo-reviewer.png`, 2 intereses). Comprobar que el mazo abre directo.
9. **Borrado de cuenta del dueño:** no uses `@jchatreview` para probar el borrado (cerraría el local de demo). Las notas mandan borrar solo con la cuenta 2.
10. **Cuentas QA (`@test`, `@test1`, `@test002`)** ven el Demo Lounge mientras el interruptor de modo revisión esté encendido; apágalo al terminar.
