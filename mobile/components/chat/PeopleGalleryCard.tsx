/**
 * JChat 3.0 — one card of the "Personas en el local" gallery: big photo (or initials), name (unless the person hid it) and
 * "Mesa {label}" (only if they chose to share it). Tapping it opens the same quick card as the row of photos.
 */

import React, { useCallback, useRef } from 'react';
import { Image, Platform, Pressable, StyleSheet, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';

import { useThemeColors } from '../../theme/colors';
import { typeCap, typeStyle } from '../../theme/typography';
import { getInitials } from '../../utils/initials';
import { galleryCardText } from '../../utils/peopleGallery';
import type { PresentPerson } from '../../utils/roomPresence';
import type { UserAnchor } from './MessageBubble';

export const GALLERY_CARD_MIN_HEIGHT = 200;
const PHOTO_HEIGHT = 124;

interface Props {
  person: PresentPerson;
  isMe: boolean;
  width: number;
  /** Opaque card + border (iOS "Reduce transparency"), instead of the translucent token. */
  solid: boolean;
  onPressPerson: (userId: string, displayName: string, anchor: UserAnchor) => void;
}

export function PeopleGalleryCard({ person, isMe, width, solid, onPressPerson }: Props) {
  const { t } = useTranslation('chat');
  const c = useThemeColors();
  const ref = useRef<View>(null);
  const text = galleryCardText(person, isMe);
  const a11yName = text.name ?? t('peopleGallery.namelessA11y');
  const a11yLabel = text.table
    ? t('peopleGallery.cardTableA11y', { name: a11yName, label: text.table })
    : t('peopleGallery.cardA11y', { name: a11yName });

  const handlePress = useCallback(() => {
    const node = ref.current;
    if (node && typeof node.measureInWindow === 'function') {
      node.measureInWindow((x, y, w, h) => onPressPerson(person.id, person.display_name, { x, y, width: w, height: h }));
    } else {
      onPressPerson(person.id, person.display_name, { x: 0, y: 0, width: 0, height: 0 });
    }
  }, [onPressPerson, person.id, person.display_name]);

  return (
    <Pressable
      ref={ref}
      testID={`gallery-person-${person.id}`}
      onPress={handlePress}
      accessibilityRole="button"
      accessibilityLabel={a11yLabel}
      style={({ pressed }) => [
        styles.card,
        { width, backgroundColor: solid ? c.bgElevated : c.galleryCard, borderColor: c.borderSubtle, opacity: pressed ? 0.8 : 1 },
      ]}
    >
      {person.avatar_url ? (
        <Image source={{ uri: person.avatar_url }} style={[styles.photo, { backgroundColor: c.bgOverlay }]} accessibilityIgnoresInvertColors />
      ) : (
        <View style={[styles.photo, styles.photoFallback, { backgroundColor: c.bgOverlay }]}>
          <Text maxFontSizeMultiplier={typeCap('compact')} style={[styles.initials, { color: c.textSecondary }]}>
            {getInitials(text.name ?? '?')}
          </Text>
        </View>
      )}
      <View style={styles.texts}>
        {isMe ? <Text style={[styles.me, { color: c.brandText }]}>{t('peopleGallery.me')}</Text> : null}
        {text.name ? (
          <Text style={[styles.name, { color: c.textPrimary }]} numberOfLines={2}>
            {text.name}
          </Text>
        ) : null}
        {text.table ? (
          <Text style={[styles.table, { color: c.textSecondary }]} numberOfLines={2}>
            {t('peopleGallery.table', { label: text.table })}
          </Text>
        ) : null}
      </View>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  card: {
    minHeight: GALLERY_CARD_MIN_HEIGHT,
    borderRadius: 14,
    borderWidth: StyleSheet.hairlineWidth,
    overflow: 'hidden',
    ...(Platform.OS === 'web' ? ({ cursor: 'pointer' } as object) : null),
  },
  photo: { width: '100%', height: PHOTO_HEIGHT },
  photoFallback: { alignItems: 'center', justifyContent: 'center' },
  initials: { fontSize: 34, fontWeight: '700' },
  texts: { padding: 10, gap: 2, flexGrow: 1 },
  me: { ...typeStyle('caption'), fontWeight: '700' },
  name: { ...typeStyle('button'), fontWeight: '600' },
  table: { ...typeStyle('caption') },
});
