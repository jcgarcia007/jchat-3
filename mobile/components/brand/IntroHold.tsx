/**
 * The native launch screen, drawn in React: dark intro-colour background and the app icon art centred, 120 pt wide
 * (contain) — the same as the expo-splash-screen config in app.config.ts, so the hand-over from the native splash
 * to the app has no visible step. Used (iOS and Android only) as the NavigationContainer `fallback` while the
 * initial link resolves, and by the intro screen while the saved session is still being read.
 * The web build has its own empty IntroHold.web.tsx: it never uses this and must not bundle the image.
 */

import React from 'react';
import { StyleSheet, View } from 'react-native';
import { Image } from 'expo-image';

import { palette } from '../../theme/tokens';

const SPLASH_ICON = require('../../assets/splash-icon.png');

/** Same width as `imageWidth` in the expo-splash-screen plugin config (app.config.ts). */
export const INTRO_HOLD_ICON_WIDTH = 120;

export default function IntroHold() {
  return (
    <View style={styles.canvas} accessible={false} importantForAccessibility="no-hide-descendants">
      <Image
        source={SPLASH_ICON}
        style={styles.icon}
        contentFit="contain"
        accessible={false}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  canvas: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: palette.brandArtIntro,
  },
  icon: {
    width: INTRO_HOLD_ICON_WIDTH,
    height: INTRO_HOLD_ICON_WIDTH,
  },
});
