/**
 * JChat 3.0 — "Personas en el local": a panel over the chat (below the top bar, the subchat tabs and the row of photos) with the
 * people of the venue as portrait cards, two per row, scrolling without limit. Same list as the row of photos (the server's).
 *
 * Closes with the X, the row's grid button, a tap outside the panel, Escape (web) — and the screen closes it when the room changes
 * or the keyboard opens (utils/peopleGallery.ts nextGalleryOpen). Translucent over the chat (token) with a blur on iOS and web only;
 * Android has no blur here (so it is opaque, in the chat theme), and iOS "Reduce transparency" gives a solid panel.
 */

import React, { useCallback, useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, BackHandler, FlatList, Platform, Pressable, StyleSheet, Text, View, findNodeHandle, type LayoutChangeEvent } from 'react-native';
import { BlurView } from 'expo-blur';
import { IconX } from '@tabler/icons-react-native';
import { useTranslation } from 'react-i18next';

import { useReduceTransparency } from '../../hooks/useReduceTransparency';
import { typeStyle } from '../../theme/typography';
import { GALLERY_SERVER_LIMIT, galleryCardWidth, galleryColors, type GalleryThemeInput } from '../../utils/peopleGallery';
import type { PresentPerson } from '../../utils/roomPresence';
import { sectionRows, tableSections } from '../../utils/tableRoomPeople';
import type { UserAnchor } from './MessageBubble';
import { PeopleGalleryCard } from './PeopleGalleryCard';

export const GALLERY_SIDE_MARGIN = 22;
const GRID_PADDING = 12;
const GRID_GAP = 10;

interface Props {
  people: PresentPerson[];
  meId: string | null | undefined;
  /** Distance from the top of the chat container to the bottom of the top bar (measured). */
  top: number;
  /** Height of the message bar (distance from the bottom of the chat container to the composer's top): the panel ends just above it,
   *  and a tap on the bar itself still counts as a tap outside (the layer covers it). */
  bottom: number;
  /** The chat room's theme (getChatTheme): the panel wears it, whatever the system's light / dark is. */
  theme: GalleryThemeInput;
  onClose: () => void;
  onPressPerson: (userId: string, displayName: string, anchor: UserAnchor) => void;
}

export function PeopleGalleryPanel({ people, meId, top, bottom, theme, onClose, onPressPerson }: Props) {
  const { t } = useTranslation('chat');
  const reduceTransparency = useReduceTransparency();
  const [panelWidth, setPanelWidth] = useState(0);
  const closeRef = useRef<View>(null);
  const blur = Platform.OS === 'ios' || Platform.OS === 'web';

  // Escape closes it (web). Focus starts on the X: screen readers announce the panel from its title / close button.
  useEffect(() => {
    if (Platform.OS === 'web') {
      const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') onClose(); };
      document.addEventListener('keydown', onKey);
      (closeRef.current as unknown as { focus?: () => void } | null)?.focus?.();
      return () => document.removeEventListener('keydown', onKey);
    }
    const handle = closeRef.current ? findNodeHandle(closeRef.current) : null;
    if (handle) {
      const timer = setTimeout(() => AccessibilityInfo.setAccessibilityFocus(handle), 300);
      return () => clearTimeout(timer);
    }
    return undefined;
  }, [onClose]);

  // Android hardware / gesture Back closes the panel first instead of leaving the chat.
  useEffect(() => {
    if (Platform.OS !== 'android') return undefined;
    const sub = BackHandler.addEventListener('hardwareBackPress', () => { onClose(); return true; });
    return () => sub.remove();
  }, [onClose]);

  const onLayout = useCallback((event: LayoutChangeEvent) => setPanelWidth(event.nativeEvent.layout.width), []);
  const cardWidth = galleryCardWidth(panelWidth, GRID_PADDING, GRID_GAP);
  const sorted = people; // the server already puts me first and the rest by most recent
  const sections = tableSections(people); // a table's subchat: "At this table" / "Visiting"
  // No blur (Android): translucency alone lets the chat text show through the gaps, so the panel is opaque there, same as Reduce transparency.
  const colors = galleryColors(theme, reduceTransparency || !blur);

  return (
    <View style={[styles.layer, { top, bottom: 0 }]} testID="people-gallery" pointerEvents="box-none">
      {/* Tap outside the panel (on the chat underneath) closes it. */}
      <Pressable style={StyleSheet.absoluteFill} onPress={onClose} accessible={false} testID="people-gallery-outside" />
      <View
        onLayout={onLayout}
        accessibilityViewIsModal
        {...(Platform.OS === 'web' ? ({ role: 'dialog', 'aria-modal': true, 'aria-label': t('peopleGallery.title') } as object) : null)}
        style={[
          styles.panel,
          { marginHorizontal: GALLERY_SIDE_MARGIN, marginBottom: bottom + 8, backgroundColor: colors.panel, borderColor: colors.cardBorder },
        ]}
      >
        {blur && !reduceTransparency ? <BlurView intensity={40} pointerEvents="none" style={StyleSheet.absoluteFill} tint={colors.blurTint} /> : null}

        <View style={[styles.header, { backgroundColor: colors.band, borderBottomColor: colors.cardBorder }]}>
          <Text style={[styles.title, { color: colors.text }]} numberOfLines={2} accessibilityRole="header">
            {t('peopleGallery.title')}
          </Text>
          <View style={[styles.count, { backgroundColor: colors.card }]}>
            <Text style={[styles.countText, { color: colors.accent }]}>{people.length}</Text>
          </View>
          <Pressable
            ref={closeRef}
            testID="people-gallery-close"
            onPress={onClose}
            accessibilityRole="button"
            accessibilityLabel={t('peopleGallery.closeA11y')}
            hitSlop={4}
            style={({ pressed }) => [styles.close, { opacity: pressed ? 0.6 : 1 }]}
          >
            <IconX size={22} color={colors.text} strokeWidth={2} />
          </Pressable>
        </View>

        {sections ? (
          <FlatList
            data={sectionRows(sections)}
            keyExtractor={(row) => row.key}
            contentContainerStyle={styles.grid}
            style={styles.list}
            keyboardShouldPersistTaps="handled"
            accessibilityLabel={t('peopleGallery.listA11y')}
            renderItem={({ item: row }) => {
              if (row.kind === 'header') {
                return (
                  <Text testID={`gallery-group-${row.group}`} accessibilityRole="header" style={[styles.groupTitle, { color: colors.text }]}>
                    {t(row.group === 'anchored' ? 'tableRoom.atTable' : 'tableRoom.visiting')} · {row.count}
                  </Text>
                );
              }
              if (row.kind === 'empty') return <Text style={[styles.hint, { color: colors.textSecondary }]}>{t('tableRoom.atTableEmpty')}</Text>;
              return cardWidth > 0 ? (
                <View style={styles.cardRow}>
                  {row.people.map((person) => (
                    <PeopleGalleryCard key={person.id} person={person} isMe={!!meId && person.id === meId} width={cardWidth} colors={colors} onPressPerson={onPressPerson} />
                  ))}
                </View>
              ) : null;
            }}
          />
        ) : (
          <FlatList
            data={sorted}
            keyExtractor={(person) => person.id}
            numColumns={2}
            columnWrapperStyle={styles.column}
            contentContainerStyle={styles.grid}
            style={styles.list}
            initialNumToRender={8}
            windowSize={7}
            removeClippedSubviews={Platform.OS === 'android'}
            keyboardShouldPersistTaps="handled"
            accessibilityLabel={t('peopleGallery.listA11y')}
            renderItem={({ item }) =>
              cardWidth > 0 ? (
                <PeopleGalleryCard person={item} isMe={!!meId && item.id === meId} width={cardWidth} colors={colors} onPressPerson={onPressPerson} />
              ) : null
            }
          />
        )}

        <View style={[styles.footer, { backgroundColor: colors.band, borderTopColor: colors.cardBorder }]}>
          {people.length >= GALLERY_SERVER_LIMIT ? (
            <Text style={[styles.hint, { color: colors.textSecondary }]}>{t('peopleGallery.latest')}</Text>
          ) : null}
          <Text style={[styles.hint, { color: colors.textSecondary }]}>{t('peopleGallery.hint')}</Text>
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  layer: { position: 'absolute', left: 0, right: 0, zIndex: 5, justifyContent: 'flex-start' },
  panel: { flex: 1, marginTop: 8, borderRadius: 18, borderWidth: StyleSheet.hairlineWidth, overflow: 'hidden' },
  header: { flexDirection: 'row', alignItems: 'center', gap: 8, paddingLeft: 14, paddingRight: 6, minHeight: 52, borderBottomWidth: StyleSheet.hairlineWidth },
  title: { ...typeStyle('button'), fontWeight: '700', flexShrink: 1 },
  count: { minWidth: 26, paddingHorizontal: 8, paddingVertical: 2, borderRadius: 13, alignItems: 'center' },
  countText: { ...typeStyle('caption'), fontWeight: '700' },
  close: { marginLeft: 'auto', width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  list: { flex: 1 },
  grid: { padding: GRID_PADDING, gap: GRID_GAP },
  column: { gap: GRID_GAP },
  cardRow: { flexDirection: 'row', gap: GRID_GAP },
  groupTitle: { ...typeStyle('button'), fontWeight: '700' },
  footer: { alignItems: 'center', paddingVertical: 8, paddingHorizontal: 12, borderTopWidth: StyleSheet.hairlineWidth, gap: 2 },
  hint: { ...typeStyle('caption'), textAlign: 'center' },
});
