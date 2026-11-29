/**
 * Web: no intro hold. AppNavigator passes no `fallback` on web and SplashScreen.web.tsx keeps the old splash, so
 * this renders nothing; it exists so the native IntroHold.tsx (and its image) never enter the web bundle.
 */

export const INTRO_HOLD_ICON_WIDTH = 120;

export default function IntroHold(): null {
  return null;
}
