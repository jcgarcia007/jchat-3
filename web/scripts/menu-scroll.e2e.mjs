// Browser check of the public menu's scrolling, at phone size. Needs a running server.
//
//   MENU_URL=http://localhost:3000/m/<slug> node scripts/menu-scroll.e2e.mjs
//
// Optional: TEMPLATES=classic,bottom-nav (?preview_template=…), BROWSER=chromium|webkit,
// GESTURE=wheel|touch (touch = CDP fling, Chromium only), SHOTS=<dir>, WEBKIT_PATH=<pw_run.sh>.
//
// Fails (exit 1) when, while the user only scrolls DOWN:
//   - the scroll position goes back up on its own, or
//   - a floating control (position: fixed) leaves the screen, or
//   - the end of the list cannot be reached.
//
// Known limit: templates that snap one dish per screen (immersive, full-bleed-reel)
// pull small wheel steps back by design, and sticky-hero-sheet has two nested
// scrollers; they are reported as FAIL here. Check those three with page-sized steps.
import { chromium, webkit, devices } from "playwright";
import { mkdirSync } from "node:fs";

const URL_ = process.env.MENU_URL;
if (!URL_) {
  console.error("MENU_URL is required");
  process.exit(2);
}
const engine = process.env.BROWSER === "webkit" ? "webkit" : "chromium";
const gesture = process.env.GESTURE === "touch" && engine === "chromium" ? "touch" : "wheel";
const templates = (process.env.TEMPLATES ?? "").split(",").filter(Boolean);
const shots = process.env.SHOTS;
if (shots) mkdirSync(shots, { recursive: true });

const browser = await (engine === "webkit" ? webkit : chromium).launch(
  engine === "webkit" && process.env.WEBKIT_PATH ? { executablePath: process.env.WEBKIT_PATH } : {},
);
const phone = devices["iPhone 14"];
// Mobile WebKit refuses mouse.wheel; the same viewport without the mobile flag accepts it.
const context = await browser.newContext(
  engine === "webkit" ? { ...phone, isMobile: false, hasTouch: false } : phone,
);

/** Runs in the page: the element that actually scrolls the menu vertically. */
function findScroller() {
  const root = document.querySelector("main[data-theme]");
  if (!root) return null;
  let best = null;
  let range = 1;
  for (const el of [root, ...root.querySelectorAll("*")]) {
    const overflow = getComputedStyle(el).overflowY;
    if (overflow !== "auto" && overflow !== "scroll") continue;
    const r = el.scrollHeight - el.clientHeight;
    if (r > range) {
      best = el;
      range = r;
    }
  }
  return best;
}

async function check(template) {
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message.slice(0, 120)));
  const url = new URL(URL_);
  if (template) url.searchParams.set("preview_template", template);
  await page.goto(url.href, { waitUntil: "load", timeout: 120_000 });
  await page.waitForSelector("main[data-theme]", { timeout: 60_000 });
  await page.waitForTimeout(1500);

  const found = await page.evaluate(`(() => {
    const el = (${findScroller})();
    window.__scroller = el;
    window.__back = [];
    window.__max = 0;
    if (!el) return null;
    // Stand-in for the floats that only appear with a cart (cart button, sheets):
    // a fixed box at the bottom of the column, placed inside the scrolled content.
    const probe = document.createElement("div");
    probe.id = "e2e-fixed-probe";
    probe.style.cssText = "position:fixed;bottom:0;left:0;width:10px;height:10px;pointer-events:none;opacity:0.01";
    (el.firstElementChild ?? el).appendChild(probe);
    let last = el.scrollTop;
    const tick = () => {
      const s = el.scrollTop;
      if (s < last - 2) window.__back.push([Math.round(last), Math.round(s)]);
      window.__max = Math.max(window.__max, s);
      last = s;
      requestAnimationFrame(tick);
    };
    tick();
    const r = el.getBoundingClientRect();
    return { x: r.x + r.width / 2, y: r.y + r.height / 2, range: el.scrollHeight - el.clientHeight };
  })()`);

  const result = { template: template || "(saved)", range: found?.range ?? 0, backwardJumps: 0, lostFloating: [], reachedEnd: true, errors };
  if (shots) await page.screenshot({ path: `${shots}/${result.template}-${engine}-1top.png` });

  if (found) {
    await page.mouse.move(found.x, found.y);
    const cdp = gesture === "touch" ? await context.newCDPSession(page) : null;
    let still = 0;
    let previous = -1;
    for (let i = 0; i < 400 && still < 12; i++) {
      if (cdp) {
        await cdp.send("Input.synthesizeScrollGesture", {
          x: Math.round(found.x),
          y: Math.round(found.y),
          yDistance: -350,
          speed: 1200,
          gestureSourceType: "touch",
          preventFling: false,
        });
      } else {
        await page.mouse.wheel(0, 120);
      }
      await page.waitForTimeout(cdp ? 250 : 40);
      const top = await page.evaluate(() => window.__scroller.scrollTop);
      still = Math.abs(top - previous) < 1 ? still + 1 : 0;
      previous = top;
      if (i === 25 && shots) await page.screenshot({ path: `${shots}/${result.template}-${engine}-2mid.png` });
    }
    await page.waitForTimeout(800);
    Object.assign(
      result,
      await page.evaluate(() => {
        const el = window.__scroller;
        const back = window.__back;
        // Floating controls must still be on screen after scrolling.
        const lost = [];
        for (const node of document.querySelectorAll("main[data-theme] *")) {
          const style = getComputedStyle(node);
          if (style.position !== "fixed" || style.display === "none" || style.visibility === "hidden") continue;
          if (style.transform !== "none" && Number(style.opacity) === 0) continue;
          const r = node.getBoundingClientRect();
          if (r.width < 8 || r.height < 8) continue;
          // Drawers parked off to the side on purpose are not "lost": only vertical displacement counts.
          if (r.bottom <= 0 || r.top >= window.innerHeight) lost.push(`${node.tagName.toLowerCase()} top=${Math.round(r.top)}`);
        }
        return {
          backwardJumps: back.length,
          firstJump: back[0] ?? null,
          lostFloating: lost.slice(0, 4),
          reachedEnd: el.scrollHeight - el.clientHeight - el.scrollTop < 4,
          range: el.scrollHeight - el.clientHeight,
        };
      }),
    );
    if (shots) await page.screenshot({ path: `${shots}/${result.template}-${engine}-3end.png` });
  }
  await page.close();
  return result;
}

let failed = 0;
for (const template of templates.length ? templates : [""]) {
  let r;
  try {
    r = await check(template);
  } catch (e) {
    r = { template, crashed: String(e.message).split("\n")[0].slice(0, 160) };
  }
  const bad = r.crashed || r.backwardJumps > 0 || r.lostFloating.length > 0 || !r.reachedEnd;
  if (bad) failed++;
  console.log(`${bad ? "FAIL" : "ok  "} ${engine}/${gesture} ${JSON.stringify(r)}`);
}
// Some WebKit builds hang on close; the results are already in, so do not wait forever.
await Promise.race([browser.close(), new Promise((r) => setTimeout(r, 5000))]);
console.log(`${failed} template(s) failed`);
process.exit(failed ? 1 : 0);
