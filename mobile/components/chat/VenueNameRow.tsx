/** JChat 3.0 — "People will see you as …" of the entry sheet (migration 301). Above the table and games card. */

import React, { useMemo } from 'react';
import { Image, Pressable, StyleSheet, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';

import { useThemeColors } from '../../theme/colors';
import { getInitials } from '../../utils/initials';

interface Props {
  /** Null = only the photo (the old "hide my name", until a choice is made). */
  name: string | null;
  avatarUrl: string | null;
  language: 'en' | 'es';
  onChange: () => void;
}

export function VenueNameRow({ name, avatarUrl, language, onChange }: Props) {
  const c = useThemeColors();
  const { i18n } = useTranslation();
  const t = useMemo(() => i18n.getFixedT(language, 'chat'), [i18n, language]);
  const shown = name ?? t('venueName.onlyPhoto');
  return (
    <View testID="venue-name-row" style={[styles.row, { borderColor: c.borderSubtle }]}>
      {avatarUrl ? (
        <Image source={{ uri: avatarUrl }} style={styles.avatar} accessibilityIgnoresInvertColors />
      ) : (
        <View style={[styles.avatar, styles.avatarEmpty, { backgroundColor: c.bgElevated }]}>
          <Text style={[styles.initials, { color: c.textSecondary }]}>{getInitials(name ?? '?')}</Text>
        </View>
      )}
      <View style={styles.texts}>
        <Text style={[styles.label, { color: c.textSecondary }]}>{t('venueName.seenAs')}</Text>
        <Text testID="venue-name-value" style={[styles.name, { color: c.textPrimary }]} numberOfLines={2}>{shown}</Text>
      </View>
      <Pressable
        testID="venue-name-change"
        onPress={onChange}
        accessibilityRole="button"
        accessibilityLabel={t('venueName.changeA11y', { name: shown })}
        hitSlop={8}
        style={({ pressed }) => [styles.button, { borderColor: c.borderSubtle, opacity: pressed ? 0.7 : 1 }]}
      >
        <Text style={[styles.buttonLabel, { color: c.brandText }]}>{t('venueName.change')}</Text>
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'center', gap: 12, borderWidth: 1, borderRadius: 14, paddingHorizontal: 14, paddingVertical: 10, minHeight: 64 },
  avatar: { width: 40, height: 40, borderRadius: 20 },
  avatarEmpty: { alignItems: 'center', justifyContent: 'center' },
  initials: { fontSize: 14, fontWeight: '700' },
  texts: { flex: 1, gap: 1 },
  label: { fontSize: 12, lineHeight: 16 },
  name: { fontSize: 15, fontWeight: '700' },
  button: { minHeight: 44, minWidth: 44, borderWidth: 1, borderRadius: 999, paddingHorizontal: 14, alignItems: 'center', justifyContent: 'center' },
  buttonLabel: { fontSize: 13, fontWeight: '700' },
});
