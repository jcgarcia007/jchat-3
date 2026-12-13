// Browser check of the panel's QR window and Salas page against a LOCAL Supabase. It seeds its own venues and owners, and removes them.
//
//   WEB_URL=http://localhost:3295 NEXT_PUBLIC_SUPABASE_URL=… NEXT_PUBLIC_SUPABASE_ANON_KEY=… SUPABASE_SERVICE_ROLE_KEY=… \
//     SHOTS=<dir> node scripts/qr-panel.e2e.mjs
//
// Needs the web server already running against the same local Supabase, the local database container with migrations 295 and 297, and macOS
// qlmanage (to turn the downloaded PDFs into pixels). Refuses a Supabase URL that is not on this machine.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, statSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { unzipSync } from "fflate";
import { chromium } from "playwright";
import sharp from "sharp";
import { prepareZXingModule, readBarcodes } from "zxing-wasm/reader";

const WEB = process.env.WEB_URL ?? "http://localhost:3295";
const SB = process.env.NEXT_PUBLIC_SUPABASE_URL;
const ANON = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
const SERVICE = process.env.SUPABASE_SERVICE_ROLE_KEY;
const SHOTS = process.env.SHOTS;
if (!SB || !ANON || !SERVICE || !/^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(SB)) {
  console.error("needs a LOCAL Supabase URL and its keys");
  process.exit(2);
}
if (SHOTS) mkdirSync(SHOTS, { recursive: true });
const require = createRequire(import.meta.url);
prepareZXingModule({ overrides: { wasmBinary: readFileSync(require.resolve("zxing-wasm/reader/zxing_reader.wasm")) } });

const run = randomUUID().slice(0, 8);
const tmp = mkdtempSync(join(tmpdir(), "c1-e2e-"));
const sql = (text) =>
  execFileSync("docker", ["exec", "-i", "supabase_db_jchat-local", "psql", "-U", "postgres", "-d", "postgres", "-At", "-v", "ON_ERROR_STOP=1"], {
    input: text,
    encoding: "utf8",
  }).trim();
const api = async (path, { method = "GET", key = SERVICE, token = key, body } = {}) => {
  const res = await fetch(`${SB}${path}`, {
    method,
    headers: { apikey: key, Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, data: text ? JSON.parse(text) : null };
};
const rpc = (fn, args) => api(`/rest/v1/rpc/${fn}`, { method: "POST", key: ANON, body: args }).then((r) => r.data);

// ── Seed ────────────────────────────────────────────────────────────────────
const password = `C1-${randomUUID()}`;
const venues = {
  a: { name: "C1 Bar Ñandú", slug: `c1a-${run}`, logo: `${WEB}/brand/jchat-icon-192.png` },
  empty: { name: "C1 Empty", slug: `c1e-${run}`, logo: `${SB}/storage/v1/object/public/nope/missing.png` },
  many: { name: "C1 Sixty", slug: `c1m-${run}`, logo: null },
};
for (const [key, v] of Object.entries(venues)) {
  v.email = `c1-${key}-${run}@example.test`;
  const made = await api("/auth/v1/admin/users", { method: "POST", body: { email: v.email, password, email_confirm: true } });
  assert.equal(made.status, 200, `create user ${key}`);
  v.owner = made.data.id;
  v.id = randomUUID();
}
const q = (s) => (s === null ? "null" : `'${String(s).replace(/'/g, "''")}'`);
sql(`begin;
insert into public.users (id, username) values ${Object.values(venues).map((v, i) => `(${q(v.owner)}, 'c1_${run}_${i}')`).join(",")} on conflict (id) do nothing;
update public.users set age_confirmed_at = now() where id in (${Object.values(venues).map((v) => q(v.owner)).join(",")});
set local session_replication_role = replica;
update public.users set plan = 'business', plan_status = 'active' where id in (${Object.values(venues).map((v) => q(v.owner)).join(",")});
insert into public.businesses (id, owner_id, name, slug, logo_url, status, is_verified) values
 ${Object.values(venues).map((v) => `(${q(v.id)}, ${q(v.owner)}, ${q(v.name)}, ${q(v.slug)}, ${q(v.logo)}, 'verified', true)`).join(",")};
set local session_replication_role = origin;
insert into public.rooms (business_id, name, is_main, icon) values ${Object.values(venues).map((v) => `(${q(v.id)}, 'Main ${v.name}', true, '💬')`).join(",")};
insert into public.rooms (business_id, name, is_main, icon) values (${q(venues.a.id)}, 'Karaoke', false, '🎶');
insert into public.tables (business_id, label, sort) values (${q(venues.a.id)}, 'Mesa 1', 1), (${q(venues.a.id)}, 'Bar', 2), (${q(venues.a.id)}, 'VIP', 3), (${q(venues.a.id)}, 'Table 1', 4);
insert into public.tables (business_id, label, sort) select ${q(venues.many.id)}, 'Mesa ' || n, n from generate_series(1, 60) n;
with sub as (
  insert into public.rooms (business_id, name, parent_room_id, is_main)
  select t.business_id, t.label, (select id from public.rooms where business_id = t.business_id and is_main), false
    from public.tables t where t.business_id = ${q(venues.a.id)} and t.label in ('Mesa 1', 'Bar') returning id, name, business_id)
update public.tables t set room_id = sub.id from sub where t.business_id = sub.business_id and t.label = sub.name;
commit;`);

const table = (label) => {
  const [token, code, roomToken] = sql(
    `select t.qr_token, t.short_code, coalesce(r.qr_token, '') from public.tables t left join public.rooms r on r.id = t.room_id where t.business_id = ${q(venues.a.id)} and t.label = ${q(label)}`,
  ).split("|");
  return { token, code, roomToken, url: `https://jchat.cloud/t/${token}` };
};
/** The readable address appears once the door has confirmed it. */
const address = async (page) => {
  const line = dialog(page).getByTestId("qr-address");
  await line.waitFor();
  return line.innerText();
};
const mainUrl = () => `https://jchat.cloud/c/${sql(`select qr_token from public.rooms where business_id = ${q(venues.a.id)} and is_main`)}`;

// ── Reading files back ──────────────────────────────────────────────────────
async function decodePixels(input, { over, width } = {}) {
  let img = sharp(input);
  if (width) img = img.resize(width);
  img = img.flatten({ background: over ?? "#f2f2f2" });
  const { data, info } = await img.ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  const found = await readBarcodes({ data: new Uint8ClampedArray(data), width: info.width, height: info.height }, { formats: ["QRCode"], maxNumberOfSymbols: 8, tryHarder: true });
  return found.map((r) => r.text);
}
function pdfPage(file) {
  execFileSync("qlmanage", ["-t", "-s", "1800", "-o", tmp, file], { stdio: "ignore" });
  return readFileSync(join(tmp, `${file.split("/").pop()}.png`));
}
const save = async (page, click) => {
  // Headless Chromium drops about one download event in eleven, also on an empty page, so a silent click is repeated once.
  const once = (timeout) => Promise.all([page.waitForEvent("download", { timeout }), click()]).then(([d]) => d);
  const download = await once(15_000).catch(() => once(60_000));
  const path = join(tmp, `${randomUUID().slice(0, 6)}-${download.suggestedFilename()}`);
  await download.saveAs(path);
  return { path, name: download.suggestedFilename() };
};

// ── Browser ─────────────────────────────────────────────────────────────────
// A document rewritten by context.route() counts as non-local for Chromium, which would then block every call to localhost.
const browser = await chromium.launch({ args: ["--disable-features=LocalNetworkAccessChecks"] });
const problems = [];
const results = [];
const check = (name) => results.push(name) && console.log("PASS ", name);

async function session(venue, viewport = { width: 1280, height: 900 }) {
  const context = await browser.newContext({ viewport, locale: "es-ES", acceptDownloads: true });
  // The panel's enforced CSP only lists the production Supabase. Add the local one and keep every other rule, so a violation still fails.
  const PROD = "https://klfsgcfoahdtkojyqspd.supabase.co";
  await context.route(`${WEB}/**`, async (route) => {
    if (route.request().resourceType() !== "document") return route.continue();
    const response = await route.fetch({ maxRedirects: 0 });
    const headers = response.headers();
    if (headers["content-security-policy"]) headers["content-security-policy"] = headers["content-security-policy"].replaceAll(PROD, `${PROD} ${SB} ${SB.replace("http", "ws")}`);
    await route.fulfill({ response, headers });
  });
  await context.addCookies([{ name: "NEXT_LOCALE", value: "es", url: WEB }]);
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: WEB });
  await context.addInitScript(() => {
    window.print = () => {
      window.__printed = true;
    };
  });
  const page = await context.newPage();
  page.on("pageerror", (e) => problems.push(`pageerror: ${e.message.slice(0, 200)}`));
  page.on("console", (m) => {
    if (m.type() === "error" && !/nope\/missing|Failed to load resource/.test(m.text())) problems.push(`console: ${m.text().slice(0, 200)}`);
  });
  await page.goto(`${WEB}/auth/login`, { waitUntil: "networkidle", timeout: 180_000 });
  await page.fill('input[type="email"]', venue.email);
  await page.fill('input[type="password"]', password);
  await page.click('button[type="submit"]');
  await page.waitForURL((u) => !u.pathname.startsWith("/auth/login"), { timeout: 120_000 });
  return { context, page };
}
const openSalas = async (page) => {
  await page.goto(`${WEB}/dashboard/chat-rooms`, { waitUntil: "networkidle", timeout: 180_000 });
  await page.waitForSelector("#salas-main", { timeout: 60_000 }).catch(async (e) => {
    await page.screenshot({ path: join(tmpdir(), "c1-salas-fallo.png") });
    console.log("URL", page.url(), "\n", (await page.innerText("body")).slice(0, 600), "\n", problems.slice(0, 8).join("\n"));
    throw e;
  });
};
const openMesas = async (page) => {
  await page.goto(`${WEB}/dashboard/tables`, { waitUntil: "networkidle", timeout: 180_000 });
};
const dialog = (page) => page.getByRole("dialog");
const link = (page) => dialog(page).getByTestId("qr-link").innerText();
const preview = (page) => dialog(page).locator("img[data-qr-url]").getAttribute("src");
const salasQr = async (page, name) => {
  await page.getByRole("button", { name: `Ver QR de ${name}` }).click();
  await dialog(page).locator("img[data-qr-url]").waitFor();
};
const mesasQr = async (page, label) => {
  await page.getByRole("button", { name: `Código QR de ${label}`, exact: true }).click();
  await dialog(page).locator("img[data-qr-url]").waitFor();
};
const close = async (page) => {
  await page.keyboard.press("Escape");
  await dialog(page).waitFor({ state: "detached" });
};
const shot = async (page, name, full = false) => SHOTS && page.screenshot({ path: join(SHOTS, `${name}.png`), fullPage: full });
const noSideScroll = (page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);

try {
  const { page, context } = await session(venues.a);

  // ── Salas: structure ──
  await openSalas(page);
  await page.getByRole("button", { name: "Ver QR de Mesa 1" }).waitFor();
  const tablesSection = page.locator('section[aria-labelledby="salas-tables"]');
  const otherSection = page.locator('section[aria-labelledby="salas-other"]');
  assert.equal(await tablesSection.locator("li").count(), 4);
  assert.equal(await otherSection.locator("li").count(), 1);
  assert.match(await otherSection.innerText(), /Karaoke/);
  assert.equal(await tablesSection.getByText("Subchat activo").count(), 2);
  assert.equal(await tablesSection.getByText("Sin subchat").count(), 2);
  assert.equal(await tablesSection.getByRole("link", { name: "Activar subchat" }).count(), 2);
  await shot(page, "salas-escritorio", true);
  check("Salas: sala principal, 4 mesas (2 con subchat) y solo «Karaoke» en otras salas");

  // ── same QR in Salas and Mesas ──
  const mesa = table("Mesa 1");
  await salasQr(page, "Mesa 1");
  assert.equal(await link(page), mesa.url);
  assert.equal(await address(page), `${venues.a.slug}.jchat.cloud/mesa1-${mesa.code}`);
  assert.match(await dialog(page).innerText(), /entra al chat del local y queda en Mesa 1/);
  await dialog(page).getByRole("button", { name: "Redondeado" }).click();
  const salasSrc = await preview(page);
  await shot(page, "ventana-qr-escritorio");
  await close(page);
  await openMesas(page);
  await mesasQr(page, "Mesa 1");
  assert.equal(await link(page), mesa.url);
  assert.equal(await dialog(page).getByRole("button", { name: "Redondeado" }).getAttribute("aria-pressed"), "true");
  assert.equal(await preview(page), salasSrc);
  check("Mesa 1: mismo enlace y mismo dibujo en Salas y en Mesas; el estilo se recuerda");

  // ── readable address, for any table name (needs migration 297) ──
  const resolved = await rpc("resolve_venue_entry", { p_venue: venues.a.slug, p_label: "mesa1", p_code: mesa.code });
  assert.equal(resolved?.[0]?.table_qr_token, mesa.token);
  await close(page);
  const spaced = table("Table 1");
  await mesasQr(page, "Table 1");
  assert.equal(await address(page), `${venues.a.slug}.jchat.cloud/table1-${spaced.code}`);
  const opened = await rpc("resolve_venue_entry", { p_venue: venues.a.slug, p_label: "table1", p_code: spaced.code });
  assert.deepEqual([opened?.[0]?.table_label, opened?.[0]?.table_qr_token], ["Table 1", spaced.token]);
  await close(page);
  check("La dirección legible mostrada abre su mesa, también «Table 1»");

  // ── downloads: what is downloaded reads as the link ──
  await mesasQr(page, "Mesa 1");
  const button = (name) => dialog(page).getByRole("button", { name, exact: true });
  for (const style of ["Cuadrado", "Puntos", "Redondeado"]) {
    for (const bg of ["Blanco", "Transparente"]) {
      for (const logo of ["Sin logo", "JChat", "Del local"]) {
        await button(style).click();
        await button(bg).click();
        await button(logo).click();
        const png = await save(page, () => button("PNG").click());
        const meta = await sharp(png.path).metadata();
        assert.ok(meta.width >= 1024, "PNG width");
        const { data } = await sharp(png.path).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
        assert.equal(data[3], bg === "Blanco" ? 255 : 0, `corner alpha ${style}/${bg}/${logo}`);
        assert.deepEqual(await decodePixels(png.path), [mesa.url], `PNG ${style}/${bg}/${logo}`);
      }
    }
  }
  check("18 combinaciones de PNG descargado (estilo × fondo × logo): 1024 px, alfa correcto y leen el enlace");
  await button("Puntos").click();
  await button("Blanco").click();
  await button("JChat").click();
  const png = await save(page, () => button("PNG").click());
  assert.equal(png.name, "c1-bar-nandu-mesa-1.png");
  const svg = await save(page, () => button("SVG").click());
  assert.deepEqual(await decodePixels(readFileSync(svg.path), { width: 1024 }), [mesa.url]);
  const card = await save(page, () => button("PDF tarjeta de mesa").click());
  assert.deepEqual(await decodePixels(pdfPage(card.path)), [mesa.url]);
  const letter = await save(page, () => button("PDF carta").click());
  assert.deepEqual(await decodePixels(pdfPage(letter.path)), [mesa.url]);
  for (const file of [card.path, letter.path]) assert.ok(statSync(file).size < 300_000, `PDF of ${statSync(file).size} bytes`);
  check("SVG, PDF tarjeta y PDF carta leen el mismo enlace que el PNG");

  // ── transparent warning, copy, share, print, keyboard ──
  await button("Transparente").click();
  assert.match(await dialog(page).innerText(), /solo sobre fondos claros/);
  await button("Blanco").click();
  await button("Copiar enlace").click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), mesa.url);
  await page.evaluate(() => {
    navigator.canShare = () => true;
    navigator.share = async (d) => {
      window.__shared = { url: d.url, files: d.files?.map((f) => `${f.name}:${f.type}`) };
    };
  });
  await button("Compartir").click();
  await page.waitForFunction(() => window.__shared);
  assert.deepEqual(await page.evaluate(() => window.__shared), { url: mesa.url, files: ["c1-bar-nandu-mesa-1.png:image/png"] });
  await page.evaluate(() => {
    navigator.share = undefined;
  });
  await button("Compartir").click();
  await dialog(page).getByText("se copió el enlace").waitFor();
  const [popup] = await Promise.all([page.waitForEvent("popup"), button("Imprimir").click()]);
  await popup.waitForSelector("img");
  await popup.waitForFunction(() => window.__printed === true, null, { timeout: 15_000 }).catch(() => problems.push("print() was not called in the popup"));
  assert.match(await popup.innerText("body"), /Mesa 1[\s\S]*Escanea para entrar al chat/);
  assert.deepEqual(await decodePixels(Buffer.from((await popup.locator("img").getAttribute("src")).split(",")[1], "base64")), [mesa.url]);
  await popup.close();
  await dialog(page).focus();
  for (let i = 0; i < 40; i++) {
    await page.keyboard.press("Tab");
    assert.ok(await page.evaluate(() => !!document.activeElement?.closest('[role="dialog"]')), "focus stays in the dialog");
  }
  await close(page);
  assert.equal(await page.evaluate(() => document.activeElement?.getAttribute("aria-label")), "Código QR de Mesa 1");
  check("Aviso de transparente, copiar, compartir (con y sin Web Share), imprimir, foco atrapado y devuelto, Escape");

  // ── change in Salas, see it in Mesas; old codes stop working ──
  await openSalas(page);
  await salasQr(page, "Mesa 1");
  await button("Cambiar QR").click();
  assert.match(await dialog(page).innerText(), /Los códigos impresos de Mesa 1 y su dirección dejarán de funcionar/);
  await button("Cambiar").click();
  await page.waitForFunction((old) => document.querySelector('[data-testid="qr-link"]')?.textContent !== old, mesa.url);
  const next = table("Mesa 1");
  assert.equal(await link(page), next.url);
  assert.notEqual(next.token, mesa.token);
  assert.notEqual(next.code, mesa.code);
  assert.notEqual(next.roomToken, mesa.roomToken);
  await dialog(page).getByTestId("qr-address").filter({ hasText: next.code }).waitFor();
  assert.equal(await address(page), `${venues.a.slug}.jchat.cloud/mesa1-${next.code}`);
  await close(page);
  assert.equal(await tablesSection.locator(`img[data-qr-url="${next.url}"]`).count(), 1, "thumbnail updated");
  await openMesas(page);
  await mesasQr(page, "Mesa 1");
  assert.equal(await link(page), next.url);
  check("Cambiar QR en Salas: cambian los tres valores, la miniatura y Mesas");

  const guest = await context.newPage();
  await guest.goto(`${WEB}/t/${mesa.token}`, { waitUntil: "networkidle", timeout: 180_000 });
  assert.equal(await guest.locator('a[href*=".jchat.cloud/t/"]').count(), 0, "old /t/ has no way in");
  await guest.goto(`${WEB}/t/${next.token}`, { waitUntil: "networkidle" });
  assert.equal(await guest.locator(`a[href="https://${venues.a.slug}.jchat.cloud/t/${next.token}"]`).count(), 1);
  assert.match(await guest.innerText("body"), /Mesa 1/);
  await shot(guest, "puerta-t-nueva");
  await guest.goto(`${WEB}/c/${mesa.roomToken}`, { waitUntil: "networkidle", timeout: 180_000 });
  assert.equal(await guest.locator('a[href*=".jchat.cloud/c/"]').count(), 0, "old room /c/ has no way in");
  assert.deepEqual(await rpc("resolve_venue_entry", { p_venue: venues.a.slug, p_label: "1", p_code: mesa.code }), []);
  assert.equal((await rpc("resolve_venue_entry", { p_venue: venues.a.slug, p_label: "1", p_code: next.code }))?.[0]?.table_qr_token, next.token);
  const noSub = table("VIP");
  await guest.goto(`${WEB}/t/${noSub.token}`, { waitUntil: "networkidle" });
  assert.equal(await guest.locator(`a[href="https://${venues.a.slug}.jchat.cloud/t/${noSub.token}"]`).count(), 1);
  const bar = table("Bar");
  await guest.goto(`${WEB}/c/${bar.roomToken}`, { waitUntil: "networkidle" });
  assert.ok((await guest.locator(`a[href*="/c/${bar.roomToken}"]`).count()) >= 1, "printed /c/ of a table room still works");
  await guest.close();
  check("Puerta web: /t/ viejo y /c/ viejo cerrados, /t/ nuevo abre; mesa sin subchat abre; /c/ impreso de otra mesa sigue");

  // ── change in Mesas, see it in Salas ──
  await button("Cambiar QR").click();
  await button("Cambiar").click();
  await page.waitForFunction((old) => document.querySelector('[data-testid="qr-link"]')?.textContent !== old, next.url);
  const third = table("Mesa 1");
  assert.equal(await link(page), third.url);
  await close(page);
  await openSalas(page);
  await salasQr(page, "Mesa 1");
  assert.equal(await link(page), third.url);
  await close(page);
  check("Cambiar QR en Mesas: Salas enseña el nuevo");

  // ── main room and another room ──
  const before = mainUrl();
  const mainCard = page.locator('section[aria-labelledby="salas-main"]');
  await mainCard.getByRole("button", { name: "Ver QR", exact: true }).click();
  await dialog(page).locator("img[data-qr-url]").waitFor();
  assert.equal(await link(page), before);
  await button("Cambiar QR").click();
  assert.match(await dialog(page).innerText(), /de esta sala dejarán de funcionar/);
  await button("Cambiar").click();
  await page.waitForFunction((old) => document.querySelector('[data-testid="qr-link"]')?.textContent !== old, before);
  assert.equal(await link(page), mainUrl());
  await close(page);
  assert.equal(await mainCard.locator(`img[data-qr-url="${mainUrl()}"]`).count(), 1);
  await salasQr(page, "Karaoke");
  assert.match(await link(page), /^https:\/\/jchat\.cloud\/c\//);
  assert.equal(await dialog(page).getByText("queda en").count(), 0);
  await close(page);
  check("Sala principal: cambiar QR actualiza ventana y miniatura; otra sala usa /c/");

  // ── print selected and ZIP ──
  await page.getByRole("checkbox", { name: "Seleccionar todas" }).check();
  await page.getByRole("checkbox", { name: `Seleccionar Main ${venues.a.name}` }).check();
  const expected = [mainUrl(), ...["Mesa 1", "Bar", "VIP", "Table 1"].map((l) => table(l).url)];
  await page.evaluate(() => {
    window.open = () => null; // a blocked pop-up falls back to a download
  });
  const sheet = await save(page, () => page.getByRole("button", { name: "Imprimir seleccionadas (5)" }).click());
  const onPage = await decodePixels(pdfPage(sheet.path));
  assert.deepEqual(onPage.sort(), [...expected].sort(), "all five cards on one Letter page read back");
  if (SHOTS) await sharp(pdfPage(sheet.path)).resize(900).png().toFile(join(SHOTS, "hoja-imprimir-seleccionadas.png"));
  const zip = await save(page, () => page.getByRole("button", { name: "Descargar ZIP" }).click());
  assert.equal(zip.name, "c1-bar-nandu-qr.zip");
  const files = unzipSync(readFileSync(zip.path));
  assert.deepEqual(Object.keys(files).sort(), [
    "c1-bar-nandu-bar.png",
    "c1-bar-nandu-main-c1-bar-nandu.png",
    "c1-bar-nandu-mesa-1.png",
    "c1-bar-nandu-table-1.png",
    "c1-bar-nandu-vip.png",
  ]);
  const inZip = [];
  for (const bytes of Object.values(files)) inZip.push(...(await decodePixels(Buffer.from(bytes))));
  assert.deepEqual(inZip.sort(), [...expected].sort());
  check("Imprimir seleccionadas (5 tarjetas en una hoja) y ZIP (5 PNG con nombre limpio) leen sus enlaces");

  // ── 375 px ──
  await page.setViewportSize({ width: 375, height: 760 });
  await openSalas(page);
  await page.getByRole("button", { name: "Ver QR de Bar" }).waitFor();
  assert.ok(await noSideScroll(page), "Salas has no sideways scroll at 375");
  await shot(page, "salas-375", true);
  await salasQr(page, "Bar");
  const box = await dialog(page).boundingBox();
  assert.ok(box.x >= 0 && box.x + box.width <= 375 && box.height <= 760, "dialog fits");
  await shot(page, "ventana-qr-375");
  await button("Cambiar QR").scrollIntoViewIfNeeded();
  await shot(page, "ventana-qr-375-abajo");
  await close(page);
  check("375 px: sin desplazamiento lateral y la ventana cabe");
  await context.close();

  // ── no tables, broken venue logo ──
  const empty = await session(venues.empty);
  await openSalas(empty.page);
  assert.match(await empty.page.locator('section[aria-labelledby="salas-tables"]').innerText(), /Todavía no hay mesas/);
  assert.match(await empty.page.locator('section[aria-labelledby="salas-other"]').innerText(), /No hay otras salas/);
  await shot(empty.page, "salas-sin-mesas", true);
  await empty.page.locator('section[aria-labelledby="salas-main"]').getByRole("button", { name: "Ver QR", exact: true }).click();
  await dialog(empty.page).locator("img[data-qr-url]").waitFor();
  await dialog(empty.page).getByRole("button", { name: "Del local" }).click();
  await dialog(empty.page).getByText("No se pudo cargar el logo del local").waitFor();
  assert.ok(!decodeURIComponent(await preview(empty.page)).includes("<image"), "no logo drawn");
  check("Local sin mesas: estados vacíos; logo del local que no carga → sin logo, con aviso");
  await empty.context.close();

  // ── 60 tables ──
  const many = await session(venues.many);
  const t0 = Date.now();
  await openSalas(many.page);
  await many.page.getByRole("button", { name: "Ver QR de Mesa 60" }).waitFor();
  const ms = Date.now() - t0;
  const section = many.page.locator('section[aria-labelledby="salas-tables"]');
  assert.equal(await section.locator("li").count(), 60);
  await section.locator("img[data-qr-url]").first().waitFor();
  const drawn = await section.locator("img[data-qr-url]").count();
  assert.ok(drawn > 0 && drawn < 40, `lazy thumbnails (drawn ${drawn})`);
  await section.locator("li").last().scrollIntoViewIfNeeded();
  await section.locator("li").last().locator("img[data-qr-url]").waitFor();
  check(`60 mesas: lista en ${ms} ms, ${drawn} miniaturas dibujadas al abrir y el resto al acercarse`);
  await many.context.close();

  assert.deepEqual(problems, []);
  check("Sin errores de página ni de consola");
  console.log(`RESULT: ${results.length} PASS`);
} finally {
  if (problems.length) console.log(problems.join("\n"));
  await browser.close();
  const ids = Object.values(venues).map((v) => q(v.id)).join(",");
  sql(`delete from public.tables where business_id in (${ids}); delete from public.rooms where business_id in (${ids}) and parent_room_id is not null;
delete from public.rooms where business_id in (${ids}); delete from public.businesses where id in (${ids});`);
  for (const v of Object.values(venues)) await api(`/auth/v1/admin/users/${v.owner}`, { method: "DELETE" });
}
