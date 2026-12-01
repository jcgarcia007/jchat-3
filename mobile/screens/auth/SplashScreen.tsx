/**
 * JChat — Intro (native: iOS and Android).
 * Drone-flight video (muted, 2.5 s) on a dark background; in its last moments the real app icon fades in on
 * top of the icon drawn in the video, then the screen goes to Welcome. Tap anywhere to skip.
 * Web keeps the old animated map splash (SplashScreen.web.tsx), so the video never enters the web bundle.
 *
 * It never blocks the start: if the video does not play within 1.2 s, or fails, or 4 s pass, it goes to
 * Welcome (one navigation only). Timing and geometry live in utils/introFlow.ts (unit-tested).
 */

import React, { useEffect, useMemo, useRef } from 'react';
import { Animated, Pressable, StyleSheet, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { useVideoPlayer, VideoView } from 'expo-video';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';
import { useNavigation } from '@react-navigation/native';
import { useTranslation } from 'react-i18next';

import { palette } from '../../theme/tokens';
import type { AuthStackParamList } from '../../navigation/AppNavigator';
import { useReduceMotion } from '../../hooks/useReduceMotion';
import { useAuth } from '../../context/AuthContext';
import IntroHold from '../../components/brand/IntroHold';
import {
  ICON_FADE_MS,
  createIntroFlow,
  introIconRect,
  watchIntroPlayer,
  type IntroFlow,
} from '../../utils/introFlow';

type SplashNav = NativeStackNavigationProp<AuthStackParamList, 'Splash'>;

const INTRO_VIDEO = require('../../assets/video/intro.mp4');
const INTRO_POSTER = require('../../assets/video/intro-poster.jpg');
const APP_ICON = require('../../assets/icon.png');

/** The real app icon, placed exactly over the icon drawn in the video. */
function RealIcon({ opacity }: { opacity: Animated.Value | number }) {
  const { width, height } = useWindowDimensions();
  const rect = useMemo(() => introIconRect(width, height), [width, height]);
  return (
    <Animated.View
      pointerEvents="none"
      style={{
        position: 'absolute',
        left: rect.left,
        top: rect.top,
        width: rect.size,
        height: rect.size,
        borderRadius: rect.radius,
        overflow: 'hidden',
        opacity,
      }}
    >
      <Image source={APP_ICON} style={styles.fill} contentFit="cover" accessible={false} />
    </Animated.View>
  );
}

/** Video + poster + the real icon fading in at the end. Mounted only when "reduce motion" is off. */
function VideoIntro({ flow }: { flow: IntroFlow }) {
  const iconOpacity = useRef(new Animated.Value(0)).current;

  const player = useVideoPlayer(INTRO_VIDEO, (p) => {
    p.loop = false;
    p.muted = true; // must not interrupt or lower the user's music
    p.audioMixingMode = 'mixWithOthers';
    p.staysActiveInBackground = false;
    p.showNowPlayingNotification = false;
    p.play();
  });

  useEffect(() => {
    flow.startVideo();
    let fadeTimer: ReturnType<typeof setTimeout> | null = null;

    const fadeIconIn = () => {
      Animated.timing(iconOpacity, { toValue: 1, duration: ICON_FADE_MS, useNativeDriver: true }).start();
    };

    // Listeners first, then the player's current state (play() already ran in the setup above).
    const stop = watchIntroPlayer(player, flow, {
      scheduleFade: (delayMs) => {
        if (delayMs <= 0) fadeIconIn();
        else fadeTimer = setTimeout(fadeIconIn, delayMs);
      },
      fadeNow: fadeIconIn,
    });

    return () => {
      if (fadeTimer !== null) clearTimeout(fadeTimer);
      stop();
      // Leaving (a session arrived, Welcome, skip): stop the video explicitly so it cannot keep playing behind the next screen.
      try {
        player.pause();
      } catch {
        // already released by the unmount
      }
    };
  }, [player, flow, iconOpacity]);

  return (
    <>
      <VideoView
        player={player}
        style={StyleSheet.absoluteFill}
        contentFit="cover"
        nativeControls={false}
        fullscreenOptions={{ enable: false }}
        allowsPictureInPicture={false}
        pointerEvents="none"
      />
      <RealIcon opacity={iconOpacity} />
    </>
  );
}

export default function SplashScreen() {
  const navigation = useNavigation<SplashNav>();
  const { t } = useTranslation('auth');
  const reduceMotion = useReduceMotion();
  // While the saved session is still being read nobody knows yet whether this user will see the intro at all:
  // signed-in users go straight to the app, so they must not get the poster or the video.
  const { loading, isAuthenticated } = useAuth();

  const navigated = useRef(false);
  const flow = useMemo(
    () =>
      createIntroFlow(
        () => {
          if (navigated.current) return;
          navigated.current = true;
          navigation.replace('Welcome');
        },
        {
          setTimeout: (fn, ms) => setTimeout(fn, ms),
          clearTimeout: (id) => clearTimeout(id as ReturnType<typeof setTimeout>),
        },
      ),
    [navigation],
  );

  // Hard cap from the moment the screen mounts, whatever the session, the video or the OS answer does.
  useEffect(() => {
    flow.startCapOnly();
    return () => flow.dispose();
  }, [flow]);

  // A session exists (restored at launch, or it arrived while the intro was playing): this screen is on its way out,
  // because the navigator swaps the stack. Nothing here may navigate any more.
  useEffect(() => {
    if (isAuthenticated) flow.dispose();
  }, [isAuthenticated, flow]);

  // The session answered and this screen is still here (nobody signed in): the intro starts and the 4 s cap is
  // re-armed from now, so a long wait does not cut the video.
  useEffect(() => {
    if (!loading && !isAuthenticated) flow.beginIntro();
  }, [loading, isAuthenticated, flow]);

  // Reduce motion: no video, the real icon for ~700 ms, then Welcome.
  useEffect(() => {
    if (!loading && !isAuthenticated && reduceMotion === true) flow.startReducedHold();
  }, [loading, isAuthenticated, reduceMotion, flow]);

  // Waiting for the session, or signed in: only the hold screen (same as the native launch screen). No poster, no
  // VideoView, no player is created (a video already playing is paused when it unmounts), and a tap does nothing.
  if (loading || isAuthenticated) return <IntroHold />;

  return (
    <Pressable
      style={styles.canvas}
      onPress={flow.skip}
      accessibilityRole="button"
      accessibilityLabel={t('splash.skip')}
    >
      {/* The poster sits under the video so nothing black shows while the player loads */}
      <Image source={INTRO_POSTER} style={StyleSheet.absoluteFill} contentFit="cover" accessible={false} />
      {reduceMotion === false ? <VideoIntro flow={flow} /> : null}
      {reduceMotion === true ? <RealIcon opacity={1} /> : null}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  canvas: {
    flex: 1,
    backgroundColor: palette.brandArtIntro,
  },
  fill: {
    width: '100%',
    height: '100%',
  },
});
