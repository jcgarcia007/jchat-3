/**
 * Intro (drone video) timing, geometry and navigation guard. Pure: no React, no native modules, so it is
 * unit-tested with fake timers (scripts/intro-flow.test.mjs). SplashScreen.tsx only wires the video player
 * and the taps to it.
 */

/** The video frame, in px. The real app icon is drawn at the same spot in the last frame. */
export const INTRO_VIDEO_W = 1080;
export const INTRO_VIDEO_H = 1920;
/** Icon drawn inside the video frame: centre (x, y) and side, in video px. */
export const INTRO_ICON_CX = 540;
export const INTRO_ICON_CY = 947;
export const INTRO_ICON_SIDE = 408;
/** iOS-style corner: ≈ 22.5 % of the side. */
export const ICON_CORNER_RATIO = 0.225;

/** The video does not start playing within this time → straight to Welcome. */
export const START_TIMEOUT_MS = 1200;
/** Hard cap from the moment the screen mounts, whatever happens. */
export const HARD_CAP_MS = 4000;
/** After the video ends the real icon stays this long before Welcome. */
export const END_HOLD_MS = 350;
/** The real icon fades in during the last stretch of the video. */
export const ICON_FADE_LEAD_MS = 400;
export const ICON_FADE_MS = 300;
/** Reduce motion: no video; the real icon on the dark background for this long. */
export const REDUCED_HOLD_MS = 700;
/** Video length (s) used for the fade when the player does not know its duration yet. */
export const INTRO_FALLBACK_DURATION_S = 2.5;

export interface IconRect {
  left: number;
  top: number;
  size: number;
  radius: number;
}

/**
 * Where the icon baked into the video lands on screen when the video is drawn with `cover`
 * (scale = max(screenW/1080, screenH/1920), centred). Same rect for the real icon on top of it.
 */
export function introIconRect(screenW: number, screenH: number): IconRect {
  const scale = Math.max(screenW / INTRO_VIDEO_W, screenH / INTRO_VIDEO_H);
  const videoW = INTRO_VIDEO_W * scale;
  const videoH = INTRO_VIDEO_H * scale;
  const offsetX = (screenW - videoW) / 2;
  const offsetY = (screenH - videoH) / 2;
  const size = INTRO_ICON_SIDE * scale;
  return {
    left: offsetX + (INTRO_ICON_CX - INTRO_ICON_SIDE / 2) * scale,
    top: offsetY + (INTRO_ICON_CY - INTRO_ICON_SIDE / 2) * scale,
    size,
    radius: size * ICON_CORNER_RATIO,
  };
}

/** When (ms after the video starts playing) the real icon starts to fade in. */
export function iconFadeDelayMs(durationSeconds: number | null | undefined): number {
  const d = durationSeconds && durationSeconds > 0 ? durationSeconds : INTRO_FALLBACK_DURATION_S;
  return Math.max(0, Math.round(d * 1000) - ICON_FADE_LEAD_MS);
}

export interface Timers {
  setTimeout: (fn: () => void, ms: number) => unknown;
  clearTimeout: (id: unknown) => void;
}

export interface IntroFlow {
  /** Start the hard cap and the "did it start?" watchdog (call once, when a video will play). */
  startVideo(): void;
  /** Start only the hard cap (while the reduce-motion answer is pending). */
  startCapOnly(): void;
  /** The video is really playing (frames are advancing). */
  videoPlaying(): void;
  /** The video reached its end. */
  videoEnded(): void;
  /** The player failed. */
  videoError(): void;
  /** Reduce motion: hold the static icon, then go. */
  startReducedHold(): void;
  /** The user tapped: go now. */
  skip(): void;
  /** Clear every timer (unmount). */
  dispose(): void;
  readonly done: boolean;
}

/**
 * One navigation, ever: the first of {skip, error, end hold, start timeout, hard cap, reduced hold}
 * wins and calls `onDone` once; every timer is cleared after it fires and on `dispose`.
 */
export function createIntroFlow(onDone: () => void, timers: Timers): IntroFlow {
  let finished = false;
  let disposed = false;
  let capId: unknown = null;
  let startId: unknown = null;
  let endId: unknown = null;
  let reducedId: unknown = null;

  const clearAll = () => {
    for (const id of [capId, startId, endId, reducedId]) {
      if (id !== null) timers.clearTimeout(id);
    }
    capId = startId = endId = reducedId = null;
  };

  const finish = () => {
    if (finished || disposed) return;
    finished = true;
    clearAll();
    onDone();
  };

  const armCap = () => {
    if (capId === null && !finished && !disposed) capId = timers.setTimeout(finish, HARD_CAP_MS);
  };

  return {
    startVideo() {
      armCap();
      if (startId === null && !finished && !disposed) startId = timers.setTimeout(finish, START_TIMEOUT_MS);
    },
    startCapOnly() {
      armCap();
    },
    videoPlaying() {
      if (startId !== null) {
        timers.clearTimeout(startId);
        startId = null;
      }
    },
    videoEnded() {
      if (finished || disposed || endId !== null) return;
      if (startId !== null) {
        timers.clearTimeout(startId);
        startId = null;
      }
      endId = timers.setTimeout(finish, END_HOLD_MS);
    },
    videoError: finish,
    startReducedHold() {
      armCap();
      if (reducedId === null && !finished && !disposed) reducedId = timers.setTimeout(finish, REDUCED_HOLD_MS);
    },
    skip: finish,
    dispose() {
      disposed = true;
      clearAll();
    },
    get done() {
      return finished;
    },
  };
}
