/**
 * Pure helpers of the custom-plan form's captcha step (WEB-C1), kept out of the component so node:test can run them.
 *   · getTokenWithTimeout: getToken() of the invisible hCaptcha never settles when the challenge is hidden or the iframe never loads;
 *     the form must not stay in "sending" forever, so after `ms` it gives up with {status:"failed"} and cancels the pending execute.
 *   · nextTabTarget: focus trap for a dialog that is NOT in the browser top layer (so that the hCaptcha challenge, a child of <body>
 *     with z-index 2147483647, can be shown above it).
 */
import type { CaptchaResult } from "@/components/InvisibleCaptcha";

/** Longest wait for a captcha answer: enough to solve a visible challenge, short enough not to leave the form hanging. */
export const CAPTCHA_TIMEOUT_MS = 120_000;

export function getTokenWithTimeout(
  get: () => Promise<CaptchaResult>,
  onTimeout: () => void,
  ms: number = CAPTCHA_TIMEOUT_MS,
  onSettled?: () => void,
): Promise<CaptchaResult> {
  // onSettled runs in EVERY outcome (ok / failed / disabled / rejection / timeout), before the promise resolves: the caller uses it to mark the
  // hCaptcha challenge as closed, because hCaptcha's own onClose is only documented for "the user dismissed the challenge", not for a solved or timed-out one.
  const done = (resolve: (r: CaptchaResult) => void, r: CaptchaResult) => {
    try {
      onSettled?.();
    } catch {
      // Best-effort.
    }
    resolve(r);
  };
  return new Promise<CaptchaResult>((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      try {
        onTimeout();
      } catch {
        // Cancelling is best-effort; the form goes back to idle either way.
      }
      done(resolve, { status: "failed" });
    }, ms);
    get().then(
      (result) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        done(resolve, result);
      },
      () => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        done(resolve, { status: "failed" });
      },
    );
  });
}

/**
 * Where Tab / Shift+Tab must send the focus to keep it inside the dialog, or null when the browser's default move is fine.
 * `focusables` are the dialog's tabbable elements in DOM order; `active` is the focused element (may be outside the dialog).
 */
export function nextTabTarget<T>(focusables: readonly T[], active: T | null, shift: boolean): T | null {
  if (focusables.length === 0) return null;
  const first = focusables[0];
  const last = focusables[focusables.length - 1];
  const idx = active === null ? -1 : focusables.indexOf(active);
  if (idx === -1) return shift ? last : first; // focus is outside the dialog: bring it in
  if (shift && active === first) return last;
  if (!shift && active === last) return first;
  return null;
}
