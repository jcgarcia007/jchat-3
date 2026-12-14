/**
 * JChat 3.0 — one card of the "Personas en el local" gallery: big photo (or initials), name (unless the person hid it) and
 * "Mesa {label}" (only if they chose to share it). Tapping it opens the same quick card as the row of photos.
 */

import React, { useCallback, useRef } from 'react';
import { Image, Platform, Pressable, StyleSheet, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';

import { typeCap, typeStyle } from '../../theme/typography';
import { getInitials } from '../../utils/initials';
import { tableText } from '../../utils/tableLabel';
import { galleryCardText, type GalleryColors } from '../../utils/peopleGallery';
import type { PresentPerson } from '../../utils/roomPresence';
import type { UserAnchor } from './MessageBubble';

export const GALLERY_CARD_MIN_HEIGHT = 200;
const PHOTO_HEIGHT = 124;

interface Props {
  person: PresentPerson;
  isMe: boolean;
  width: number;
  /** Colours of the chat's theme (utils/peopleGallery.ts galleryColors). */
  colors: GalleryColors;
  onPressPerson: (userId: string, displayName: string, anchor: UserAnchor) => void;
}

export function PeopleGalleryCard({ person, isMe, width, colors, onPressPerson }: Props) {
  const { t } = useTranslation('chat');
  const ref = useRef<View>(null);
  const text = galleryCardText(person, isMe);
  const a11yName = text.name ?? t('peopleGallery.namelessA11y');
  // "Table X" without "Table Table 1" when the venue already named it that way.
  const table = text.table ? tableText(text.table, (label) => t('peopleGallery.table', { label })) : null;
  const a11yLabel = table
    ? t('peopleGallery.cardTableA11y', { name: a11yName, table })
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
        { width, backgroundColor: colors.card, borderColor: colors.cardBorder, opacity: pressed ? 0.8 : 1 },
      ]}
    >
      {person.avatar_url ? (
        <Image source={{ uri: person.avatar_url }} style={[styles.photo, { backgroundColor: colors.photoBg }]} accessibilityIgnoresInvertColors />
      ) : (
        <View style={[styles.photo, styles.photoFallback, { backgroundColor: colors.photoBg }]}>
          <Text maxFontSizeMultiplier={typeCap('compact')} style={[styles.initials, { color: colors.textSecondary }]}>
            {getInitials(text.name ?? '?')}
          </Text>
        </View>
      )}
      <View style={styles.texts}>
        {isMe ? <Text style={[styles.me, { color: colors.accent }]}>{t('peopleGallery.me')}</Text> : null}
        {text.name ? (
          <Text style={[styles.name, { color: colors.text }]} numberOfLines={2}>
            {text.name}
          </Text>
        ) : null}
        {person.handle ? (
          <Text testID={`gallery-handle-${person.id}`} style={[styles.table, { color: colors.textSecondary }]} numberOfLines={1}>
            {person.handle}
          </Text>
        ) : null}
        {table ? (
          <Text style={[styles.table, { color: colors.textSecondary }]} numberOfLines={2}>
            {table}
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
