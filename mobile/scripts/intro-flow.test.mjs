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

// ── waiting for the saved session (signed-in users never reach the intro) ─────────────────────────────────────────
test('waiting → intro: beginIntro re-arms the 4 s cap from that moment, so a long wait does not cut the video', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly(); // screen mounted, session still loading
  ft.advance(3000);
  flow.startVideo(); // the video mounts (child effect runs before the parent's)
  flow.beginIntro(); // session answered, nobody signed in
  ft.advance(1000); // 4000 since mount: the ORIGINAL cap would have fired here
  assert.equal(calls(), 0, 'the cap was re-armed');
  flow.videoPlaying();
  ft.advance(2999); // 3000 + 3999 = 6999 since mount
  assert.equal(calls(), 0);
  ft.advance(1); // 4000 after the intro began
  assert.equal(calls(), 1);
});

test('the wait itself is capped at 4 s from mount: no session answer → Welcome, once; later calls do nothing', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  ft.advance(3999);
  assert.equal(calls(), 0);
  ft.advance(1);
  assert.equal(calls(), 1);
  flow.beginIntro();
  flow.startVideo();
  ft.advance(10000);
  assert.equal(calls(), 1);
  assert.equal(ft.pendingCount, 0);
});

test('a session that appears during the wait unmounts the screen: dispose, no navigation, no timers left, beginIntro is a no-op', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  ft.advance(1500);
  flow.dispose(); // AppNavigator swapped to the main stack
  assert.equal(ft.pendingCount, 0);
  flow.beginIntro();
  flow.startReducedHold();
  ft.advance(10000);
  assert.equal(calls(), 0);
  assert.equal(ft.pendingCount, 0);
});

test('beginIntro runs once; the video watchdog and the reduced hold start from the intro, not from mount', () => {
  const a = setup();
  a.flow.startCapOnly();
  a.ft.advance(2000);
  a.flow.beginIntro();
  a.flow.beginIntro();
  a.flow.startVideo();
  a.ft.advance(1199);
  assert.equal(a.calls(), 0, 'the 1.2 s start watchdog counts from startVideo, not from mount');
  a.ft.advance(1);
  assert.equal(a.calls(), 1);

  const b = setup();
  b.flow.startCapOnly();
  b.ft.advance(2500);
  b.flow.beginIntro();
  b.flow.startReducedHold();
  b.ft.advance(699);
  assert.equal(b.calls(), 0);
  b.ft.advance(1);
  assert.equal(b.calls(), 1);
});

test('skip, error and the end hold still end a re-armed intro with a single navigation', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  ft.advance(2000);
  flow.startVideo();
  flow.beginIntro();
  flow.skip();
  flow.videoError();
  flow.videoEnded();
  ft.advance(10000);
  assert.equal(calls(), 1);
  assert.equal(ft.pendingCount, 0);
});

// ── watchIntroPlayer: the playingChange race (play() runs in the player setup, before the effect subscribes) ──────
function fakePlayer({ playing = false, status = 'loading', duration = 2.5, currentTime = 0 } = {}) {
  const log = [];
  const listeners = { playingChange: [], playToEnd: [], statusChange: [] };
  const p = {
    duration,
    currentTime,
    get playing() {
      log.push('read:playing');
      return playing;
    },
    get status() {
      log.push('read:status');
      return status;
    },
    addListener(event, cb) {
      log.push(`listen:${event}`);
      listeners[event].push(cb);
      return {
        remove() {
          listeners[event] = listeners[event].filter((x) => x !== cb);
        },
      };
    },
    emit(event, payload) {
      for (const cb of [...listeners[event]]) cb(payload);
    },
    listenerCount: () => Object.values(listeners).reduce((n, l) => n + l.length, 0),
    log,
  };
  return p;
}

function watchSetup(playerOpts) {
  const ft = fakeTimers();
  let navigations = 0;
  const flow = F.createIntroFlow(() => {
    navigations += 1;
  }, ft.timers);
  const fades = [];
  let fadeNow = 0;
  const player = fakePlayer(playerOpts);
  flow.startVideo();
  const stop = F.watchIntroPlayer(player, flow, { scheduleFade: (ms) => fades.push(ms), fadeNow: () => (fadeNow += 1) });
  return { ft, flow, player, stop, fades, navigations: () => navigations, fadeNow: () => fadeNow };
}

test('the fade delay discounts what has already played', () => {
  assert.equal(F.iconFadeRemainingMs(2.5, 0), 2100);
  assert.equal(F.iconFadeRemainingMs(2.5, 0.8), 1300);
  assert.equal(F.iconFadeRemainingMs(2.5, 2.3), 0);
  assert.equal(F.iconFadeRemainingMs(2.5, 9), 0);
  assert.equal(F.iconFadeRemainingMs(null, null), 2100);
  assert.equal(F.iconFadeRemainingMs(0, undefined), 2100);
  assert.equal(F.iconFadeRemainingMs(2.5, -1), 2100);
});

test('already playing when we subscribe: playback is seen once, the 1.2 s watchdog is off, the fade is scheduled with the remaining time', () => {
  const w = watchSetup({ playing: true, currentTime: 0.5 });
  assert.deepEqual(w.fades, [1600]); // 2100 - 500
  w.ft.advance(1200);
  assert.equal(w.navigations(), 0, 'the video was NOT cut at 1.2 s');
  w.ft.advance(2800); // 4000: only the hard cap is left
  assert.equal(w.navigations(), 1);
});

test('listeners are registered before the current state is read (so nothing falls in the gap)', () => {
  const w = watchSetup({ playing: true });
  const firstRead = w.player.log.findIndex((e) => e.startsWith('read:'));
  const lastListen = w.player.log.map((e, i) => (e.startsWith('listen:') ? i : -1)).reduce((a, b) => Math.max(a, b), -1);
  assert.ok(lastListen >= 0 && firstRead > lastListen, w.player.log.join(' > '));
  assert.deepEqual(w.player.log.filter((e) => e.startsWith('listen:')), ['listen:playingChange', 'listen:playToEnd', 'listen:statusChange']);
});

test('playingChange later: same routine, and a repeated event does not run it twice', () => {
  const w = watchSetup({ playing: false });
  assert.deepEqual(w.fades, []);
  w.ft.advance(300);
  w.player.currentTime = 0.3;
  w.player.emit('playingChange', { isPlaying: true });
  w.player.emit('playingChange', { isPlaying: true });
  assert.deepEqual(w.fades, [1800]);
  w.ft.advance(1500); // 1800 total: watchdog off
  assert.equal(w.navigations(), 0);
});

test('listener and initial check share the routine: playing at subscribe + a later event is still one run', () => {
  const w = watchSetup({ playing: true });
  w.player.emit('playingChange', { isPlaying: true });
  w.player.emit('playingChange', { isPlaying: false });
  w.player.emit('playingChange', { isPlaying: true });
  assert.equal(w.fades.length, 1);
});

test('never started: the 1.2 s watchdog still sends to Welcome', () => {
  const w = watchSetup({ playing: false });
  w.ft.advance(1200);
  assert.equal(w.navigations(), 1);
});

test('status already "error" at mount → Welcome at once; an error later does the same', () => {
  const a = watchSetup({ status: 'error' });
  assert.equal(a.navigations(), 1);
  assert.deepEqual(a.fades, []);
  const b = watchSetup({ status: 'loading' });
  b.player.emit('statusChange', { status: 'readyToPlay' });
  assert.equal(b.navigations(), 0);
  b.player.emit('statusChange', { status: 'error' });
  assert.equal(b.navigations(), 1);
});

test('playToEnd fades the icon in now and holds 350 ms before Welcome; cleanup removes every listener', () => {
  const w = watchSetup({ playing: true });
  w.player.emit('playToEnd');
  assert.equal(w.fadeNow(), 1);
  w.ft.advance(349);
  assert.equal(w.navigations(), 0);
  w.ft.advance(1);
  assert.equal(w.navigations(), 1);
  assert.equal(w.player.listenerCount(), 3);
  w.stop();
  assert.equal(w.player.listenerCount(), 0);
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

test('native splash: the player is wired through watchIntroPlayer (no private playingChange listener that can race)', () => {
  assert.ok(native.includes('watchIntroPlayer(player, flow'));
  assert.ok(!native.includes("addListener('playingChange'"));
});

test('native splash: it waits for the session — only IntroHold (no poster, no VideoView, no player) while loading; tap only in the intro phase', () => {
  assert.ok(native.includes("import { useAuth } from '../../context/AuthContext'"));
  assert.ok(native.includes('const { loading, isAuthenticated } = useAuth();'));
  const hold = native.indexOf('if (loading || isAuthenticated) return <IntroHold />;');
  assert.ok(hold > 0, 'missing the waiting / signed-in branch');
  // everything that loads the poster or creates the player sits after that early return
  for (const needle of ['<Pressable', 'source={INTRO_POSTER}', '<VideoIntro flow={flow} />', 'onPress={flow.skip}']) {
    assert.ok(native.indexOf(needle) > hold, `${needle} must come after the waiting branch`);
  }
  assert.ok(native.includes('if (!loading && !isAuthenticated) flow.beginIntro();'));
  assert.ok(native.includes('if (!loading && !isAuthenticated && reduceMotion === true) flow.startReducedHold();'));
});

test('native splash: with a session (at launch or arriving mid-intro) only IntroHold, no player, no navigation; a playing video is paused on the way out', () => {
  // signed in: the flow is disposed (no timers, no navigation) and the hold screen is returned before any player exists
  assert.ok(native.includes('if (isAuthenticated) flow.dispose();'));
  assert.equal(native.split('<IntroHold').length - 1, 1, 'one hold branch for waiting and signed-in');
  assert.ok(native.indexOf('useVideoPlayer(INTRO_VIDEO') < native.indexOf('export default function SplashScreen'), 'the player lives in VideoIntro, never in SplashScreen');
  assert.equal(native.split('useVideoPlayer(').length - 1, 1);
  // explicit pause in the cleanup of the video effect (guarded: the unmount may already have released the player)
  assert.match(native, /stop\(\);\s*\/\/[^\n]*\n\s*try \{\s*player\.pause\(\);\s*\} catch \{/);
  // never navigates for a signed-in user: the only navigation is the single guarded replace('Welcome')
  assert.equal(native.split('navigation.replace(').length - 1, 1);
});

test('a session that arrives mid-intro (video playing): dispose → no navigation, no timers, even with the video events still firing', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  flow.beginIntro();
  flow.startVideo();
  flow.videoPlaying(2.5);
  ft.advance(1200); // the video is part-way through
  flow.dispose(); // the session arrived: AppNavigator swaps the stack
  assert.equal(ft.pendingCount, 0);
  flow.videoEnded();
  flow.videoError();
  flow.skip();
  ft.advance(10000);
  assert.equal(calls(), 0, 'nothing navigates after the session arrived');
  assert.equal(ft.pendingCount, 0);
});

test('a session already there when the screen mounts: dispose before the intro begins → beginIntro, reduced hold and video events are no-ops', () => {
  const { ft, flow, calls } = setup();
  flow.startCapOnly();
  flow.dispose(); // isAuthenticated true on the first render
  flow.beginIntro();
  flow.startReducedHold();
  flow.startVideo();
  flow.videoPlaying(2.5);
  ft.advance(10000);
  assert.equal(calls(), 0);
  assert.equal(ft.pendingCount, 0);
});

test('IntroHold: dark intro colour + splash-icon.png at 120 pt (contain) like the native splash; web has an empty one', () => {
  const hold = read('components/brand/IntroHold.tsx');
  const holdWeb = read('components/brand/IntroHold.web.tsx');
  assert.ok(hold.includes('palette.brandArtIntro'));
  assert.ok(hold.includes("require('../../assets/splash-icon.png')"));
  assert.ok(hold.includes('INTRO_HOLD_ICON_WIDTH = 120'));
  assert.ok(hold.includes('contentFit="contain"'));
  assert.match(read('app.config.ts'), /imageWidth: 120,/, 'same width as the expo-splash-screen config');
  assert.ok(!/#[0-9a-fA-F]{6}\b/.test(hold), 'no loose hex');
  assert.ok(!holdWeb.includes('splash-icon') && !holdWeb.includes('expo-image') && holdWeb.includes('return null'));
});

test('AppNavigator: the only change is a fallback on NavigationContainer, native only (web keeps none)', () => {
  const nav = read('navigation/AppNavigator.tsx');
  assert.equal(nav.split('fallback=').length - 1, 1);
  assert.ok(nav.includes("fallback={Platform.OS !== 'web' ? <IntroHold /> : undefined}"));
  assert.ok(nav.includes("import IntroHold from '../components/brand/IntroHold';"));
});

test('AppNavigator: Splash and Welcome get a dark container (no light flash); no global theme, defaultScreenOptions untouched', () => {
  const nav = read('navigation/AppNavigator.tsx');
  assert.match(nav, /const introScreenOptions: NativeStackNavigationOptions = \{\s*contentStyle: \{ backgroundColor: palette\.brandArtIntro \},\s*\};/);
  assert.ok(nav.includes('<AuthStack.Screen name="Splash" component={SplashScreen} options={introScreenOptions} />'));
  assert.match(nav, /<AuthStack\.Screen name="Welcome" component=\{WelcomeScreen\} options=\{\{ \.\.\.introScreenOptions, animation: 'none' \}\} \/>/);
  // the other auth screens keep the default options (they are light in light mode)
  assert.ok(nav.includes('<AuthStack.Screen name="Login" component={LoginScreen} />'));
  assert.equal(nav.split('introScreenOptions').length - 1, 3, 'declared once, used by Splash and Welcome only');
  assert.match(nav, /const defaultScreenOptions: NativeStackNavigationOptions = \{\s*headerShown: false,\s*\};/);
  assert.ok(!/<NavigationContainer[^>]*\btheme=/.test(nav), 'no global theme on the NavigationContainer');
});

test('ConfirmAgeScreen: cold start with a saved session shows IntroHold (not the light spinner) while the age is read; sign-in/sign-up and web keep the spinner', () => {
  const age = read('screens/auth/ConfirmAgeScreen.tsx');
  assert.ok(age.includes("import IntroHold from '../../components/brand/IntroHold';"));
  assert.match(age, /const \{ ageStatus, refreshAge, signOut, justSignedIn \} = useAuth\(\);/);
  assert.match(age, /if \(ageStatus === 'loading'\) \{[\s\S]*?if \(Platform\.OS !== 'web' && !justSignedIn\) return <IntroHold \/>;\s*return \(\s*<View style=\{\[\.\.\.frame, styles\.centerFill\]\}>\s*<Spinner color=\{c\.brandText\} \/>/);
  assert.equal(age.split('<IntroHold').length - 1, 1, 'only the loading branch');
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
