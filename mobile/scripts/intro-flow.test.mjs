// Intro (drone video): timing, geometry, one-navigation guard (utils/introFlow.ts) and the wiring rules that
// keep it safe for the stores and out of the web bundle.
//   node --test scripts/intro-flow.test.mjs

import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import ts from 'typescript';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
const read = (p) => readFileSync(join(ROOT, p), 'utf8');

const dir = mkdtempSync(join(tmpdir(), 'intro-flow-'));
const { outputText } = ts.transpileModule(read('utils/introFlow.ts'), {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 },
});
writeFileSync(join(dir, 'introFlow.mjs'), outputText);
const F = await import(pathToFileURL(join(dir, 'introFlow.mjs')).href);

/** Fake timers: nothing runs until `advance`. */
function fakeTimers() {
  let now = 0;
  let nextId = 1;
  const pending = new Map();
  return {
    timers: {
      setTimeout(fn, ms) {
        const id = nextId++;
        pending.set(id, { at: now + ms, fn });
        return id;
      },
      clearTimeout(id) {
        pending.delete(id);
      },
    },
    advance(ms) {
      const target = now + ms;
      for (;;) {
        let next = null;
        for (const [id, t] of pending) if (t.at <= target && (next === null || t.at < next.t.at)) next = { id, t };
        if (next === null) break;
        pending.delete(next.id);
        now = next.t.at;
        next.t.fn();
      }
      now = target;
    },
    get pendingCount() {
      return pending.size;
    },
  };
}

function setup() {
  const ft = fakeTimers();
  let calls = 0;
  const flow = F.createIntroFlow(() => {
    calls += 1;
  }, ft.timers);
  return { ft, flow, calls: () => calls };
}

test('the icon rect follows the video drawn with cover, not screen percentages', () => {
  // exactly the video frame: scale 1, icon 408 px centred at (540, 947)
  const a = F.introIconRect(1080, 1920);
  assert.deepEqual([a.left, a.top, a.size], [336, 743, 408]);
  assert.ok(Math.abs(a.radius - 408 * 0.225) < 1e-9);
  // other screens: the icon centre stays at the video's centre-x, and its size scales with the cover scale
  for (const [w, h] of [[1170, 2532], [390, 844], [1536, 2048], [360, 640]]) {
    const r = F.introIconRect(w, h);
    const scale = Math.max(w / 1080, h / 1920);
    assert.ok(Math.abs(r.size - 408 * scale) < 1e-9, `${w}x${h} size`);
    assert.ok(Math.abs(r.left + r.size / 2 - w / 2) < 1e-6, `${w}x${h} centre x is the screen centre`);
    assert.ok(Math.abs(r.top + r.size / 2 - ((h - 1920 * scale) / 2 + 947 * scale)) < 1e-6, `${w}x${h} centre y`);
    assert.ok(Math.abs(r.radius - r.size * 0.225) < 1e-9, `${w}x${h} corner ≈ 22.5 %`);
  }
});

test('the icon fade starts 400 ms before the end; unknown duration falls back to 2.5 s', () => {
  assert.equal(F.iconFadeDelayMs(2.5), 2100);
  assert.equal(F.iconFadeDelayMs(3), 2600);
  assert.equal(F.iconFadeDelayMs(null), 2100);
  assert.equal(F.iconFadeDelayMs(0), 2100);
  assert.equal(F.iconFadeDelayMs(0.2), 0);
});

test('video ends → 350 ms later one navigation', () => {
  const { ft, flow, calls } = setup();
  flow.startVideo();
  flow.videoPlaying();
  ft.advance(2500);
  flow.videoEnded();
  ft.advance(349);
  assert.equal(calls(), 0);
  ft.advance(1);
  assert.equal(calls(), 1);
  ft.advance(10000);
  assert.equal(calls(), 1, 'the hard cap and the other timers were cleared');
  assert.equal(ft.pendingCount, 0);
});

test('a tap skips at once; nothing fires afterwards', () => {
  const { ft, flow, calls } = setup();
  flow.startVideo();
  flow.videoPlaying();
  ft.advance(300);
  flow.skip();
  assert.equal(calls(), 1);
  flow.videoEnded();
  flow.skip();
  ft.advance(10000);
  assert.equal(calls(), 1);
  assert.equal(ft.pendingCount, 0);
});

test('video does not start within 1200 ms → Welcome; if it does start, that watchdog is off', () => {
  const a = setup();
  a.flow.startVideo();
  a.ft.advance(1199);
  assert.equal(a.calls(), 0);
  a.ft.advance(1);
  assert.equal(a.calls(), 1);

  const b = setup();
  b.flow.startVideo();
  b.ft.advance(500);
  b.flow.videoPlaying();
  b.ft.advance(2000); // 2500 total: past 1200, no navigation yet
  assert.equal(b.calls(), 0);
  b.ft.advance(1500); // 4000: the hard cap
  assert.equal(b.calls(), 1);
});

test('player error → Welcome immediately', () => {
  const { flow, calls } = setup();
  flow.startVideo();
  flow.videoError();
  assert.equal(calls(), 1);
});

test('hard cap: 4000 ms from mount whatever happens, even with only the cap armed (reduce-motion answer pending)', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  ft.advance(3999);
  assert.equal(calls(), 0);
  ft.advance(1);
  assert.equal(calls(), 1);
});

test('reduce motion: ~700 ms with the icon, then Welcome (no video watchdog, no video)', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  flow.startReducedHold();
  ft.advance(699);
  assert.equal(calls(), 0);
  ft.advance(1);
  assert.equal(calls(), 1);
});

test('only one navigation, however many events arrive together', () => {
  const { ft, flow, calls } = setup();
  flow.startVideo();
  flow.videoEnded();
  flow.videoEnded();
  flow.videoError();
  flow.skip();
  flow.startReducedHold();
  ft.advance(10000);
  assert.equal(calls(), 1);
  assert.equal(flow.done, true);
});

test('dispose (unmount) clears every timer and nothing navigates afterwards', () => {
  const { ft, flow, calls } = setup();
  flow.startVideo();
  flow.videoEnded();
  flow.startReducedHold();
  assert.ok(ft.pendingCount > 0);
  flow.dispose();
  assert.equal(ft.pendingCount, 0);
  ft.advance(10000);
  flow.skip();
  assert.equal(calls(), 0);
});

// ── wiring rules (source checks: the screen needs the native player, so it is not rendered here) ──────────────
const native = read('screens/auth/SplashScreen.tsx');
const web = read('screens/auth/SplashScreen.web.tsx');

test('native splash: muted, mixes with other audio, no background play / now-playing, no loop, no PiP or fullscreen', () => {
  for (const needle of [
    'p.muted = true',
    "p.audioMixingMode = 'mixWithOthers'",
    'p.staysActiveInBackground = false',
    'p.showNowPlayingNotification = false',
    'p.loop = false',
    'nativeControls={false}',
    'allowsPictureInPicture={false}',
    'fullscreenOptions={{ enable: false }}',
    'contentFit="cover"',
  ]) {
    assert.ok(native.includes(needle), `missing: ${needle}`);
  }
});

test('native splash: tap anywhere skips, accessible as a translated button, one Welcome navigation', () => {
  assert.ok(native.includes('onPress={flow.skip}'));
  assert.ok(native.includes('accessibilityRole="button"'));
  assert.ok(native.includes("accessibilityLabel={t('splash.skip')}"));
  assert.equal(native.split("navigation.replace('Welcome')").length - 1, 1);
  assert.ok(native.includes('navigated.current'));
});

test('native splash: reduce motion never mounts the video; the poster alone shows while the answer is pending', () => {
  assert.ok(native.includes('reduceMotion === false ? <VideoIntro'));
  assert.ok(native.includes('reduceMotion === true ? <RealIcon'));
  assert.ok(native.includes('useReduceMotion'));
});

test('the video and expo-video are referenced by the native splash only (nothing else, and not the web splash)', () => {
  assert.ok(!web.includes('expo-video') && !web.includes('intro.mp4') && !web.includes('introFlow'));
  const offenders = [];
  const walk = (d) => {
    for (const name of readdirSync(d)) {
      if (name === 'node_modules' || name === 'scripts' || name.startsWith('.') || name === 'ios' || name === 'android') continue;
      const p = join(d, name);
      if (statSync(p).isDirectory()) walk(p);
      else if (/\.(ts|tsx|js|jsx)$/.test(name) && !/screens[\\/]auth[\\/]SplashScreen\.tsx$/.test(p)) {
        const src = readFileSync(p, 'utf8');
        if (/expo-video|intro\.mp4/.test(src)) offenders.push(relative(ROOT, p));
      }
    }
  };
  walk(ROOT);
  assert.deepEqual(offenders, [], `only screens/auth/SplashScreen.tsx may load the video: ${offenders.join(', ')}`);
  assert.ok(native.includes("require('../../assets/video/intro.mp4')"));
});

test('i18n: "Skip intro" / "Saltar intro" under auth.splash; token #000010; native launch screen is #000010 (also dark)', () => {
  assert.equal(JSON.parse(read('i18n/locales/en/auth.json')).splash.skip, 'Skip intro');
  assert.equal(JSON.parse(read('i18n/locales/es/auth.json')).splash.skip, 'Saltar intro');
  assert.match(read('theme/tokens.ts'), /brandArtIntro:\s*'#000010'/);
  const cfg = read('app.config.ts');
  assert.match(cfg, /'expo-splash-screen',\s*\{\s*backgroundColor: '#000010',\s*image: '\.\/assets\/splash-icon\.png',[\s\S]*?dark: \{ backgroundColor: '#000010', image: '\.\/assets\/splash-icon\.png' \},/);
  assert.doesNotMatch(native, /#[0-9a-fA-F]{6}\b/, 'no loose hex in the splash');
});
