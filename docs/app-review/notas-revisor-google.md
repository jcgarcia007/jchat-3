# Instructions for Google Play review (Play Console → App content → "App access" and "Notes")

> **Actualizado para el Lote H · 2026-11-28.** Mismo estado, flujo (modo revisión, cuenta 1 dueña / cuenta 2 cliente) y mismas pendientes que `notas-revisor-apple.md` (sección "Pendiente de Juan": interruptor de pagos apagado y sus condiciones, seed, avatares, PIN, borrado). Las credenciales las pone Juan en los marcadores `<CREDENCIAL_REVISOR_1>` (@jchatreview: correo / contraseña), `<CREDENCIAL_REVISOR_2>` (@jchatreview2) y `<PIN_MODO_TRABAJO>`; no se guardan aquí. Google no tiene un límite tan corto como Apple para este campo, pero conviene mantenerlo breve.
> Texto pegable: desde `---` hasta el final de "Data safety".

---

**App access — all or part of the app is restricted.** Instructions:

JChat opens a venue's chat only when the phone is physically inside it. So that you can test without travelling, we turned on a **review mode**: while it is on (it expires by itself, 30 days at most), the two accounts below can see and enter the demo venue **"JChat Demo Lounge"** from anywhere, even with location turned off. The server controls it: it applies only to those accounts and that venue, every use is logged, and the venue is not visible to any other user. For everyone else and every other venue the app still requires physical presence.

1. **Account 1 – venue owner** `jchatreview`: `<CREDENCIAL_REVISOR_1>` (e-mail / password). Business side: web dashboard https://jchat.cloud/dashboard (same credentials) and **Settings → Work Mode** → JChat Demo Lounge → PIN `<PIN_MODO_TRABAJO>`.
2. **Account 2 – customer** `jchatreview2`: `<CREDENCIAL_REVISOR_2>` (e-mail / password). A normal customer; use it for everything below.
3. Both accounts: no 2-step verification, no SMS code. On first sign-in accept the terms and enter a date of birth that makes you 21 or older (for example 01/01/1990); only the year is stored.
4. With account 2 open the **Map** or **Nearby** tab, tap **JChat Demo Lounge** (listed even if you are far away) → **Enter chat**. Location "while using the app" is optional here; when allowed it is used only to confirm presence, is never shown to other people and coordinates are not stored.

**What you can test (account 2)**
- Chat in the Main Room (enter it first, before ordering); long-press a message to **Report** or **Block**. Chat messages are deleted after 24 hours (pinned messages and messages under review because of a report are kept); the chat says so.
- **+ → Games**: Match (account 2's profile is already complete: the deck opens directly) and Truth or Dare (pick a category to publish a card).
- **Menu** (six items) → add one → checkout; two demo offers in **Offers**. **In-app payments are switched off on the server for this release**: the payment screen opens and shows "This venue doesn't accept in-app payments yet. You can order at the counter." with the Pay button disabled. No card form, Google Pay sheet or charge appears; venues collect payment at the counter. Gifts show the same notice.
- **Direct messages** from any profile; ⋯ menu to report or block.
- **Settings → Delete account** (immediate and permanent: use it last).

**Work Mode (account 1).** Tables, orders and kitchen display; staff record cash or external-card payments. This build has no card reader, Tap to Pay, card-link/QR charging or printer support.

**User-generated content (UGC policy).** Users can report and block from every place where people see other people's content (messages, direct messages, profiles, posts, comments, stories, Match profiles, Truth or Dare results). A person reviews reports within 24 hours (moderation queue); content is hidden and accounts suspended when needed. Chat, comments and direct messages pass a word filter; photos in direct messages and Match are scanned with Google Cloud Vision SafeSearch and explicit images are blocked. Support: https://jchat.cloud/help (**Settings → Help center**), **Settings → Contact us**, safety@jchat.cloud.

**Account deletion.** In the app: **Settings → Delete account** (immediate; profile, photos and messages are removed). On the web: https://jchat.cloud/account/delete (use this URL in the Data safety form). Venue owners can delete too: the venue closes and sales records are kept without personal data.

**Payments policy.** JChat sells no digital goods, subscriptions or app features, and takes no payment in the app in this version (switched off on the server), so Google Play Billing is not used. The app is for physical food and drink consumed at the venue.

**Alcohol.** Some venues list alcohol. Nothing is shipped or delivered: staff serve it at the venue and check ID. Items marked 21+ show a notice. The app is for adults (18+).

**Permissions.** Location (while in use; venue presence), camera/photos/microphone (profile and chat photos, voice notes), notifications, biometrics (optional app lock). No Bluetooth, NFC, phone-state or nearby-devices permissions. No background location, no advertising ID.

**Data safety.** Answers match the App Privacy labels on iOS (`google-data-safety.md`).
