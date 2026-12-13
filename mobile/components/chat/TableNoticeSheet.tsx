/**
 * JChat 3.0 — "Show my table", once: for someone already inside the venue who scans a table and never saw the notice. The same row
 * as the entry sheet and one button. Their table is not shown until they press
 * "Done" (server rule, migration 298); Back closes it without accepting.
 */

import React from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';

import { AppModal } from '../common/AppModal';
import { EntryCard, TableChoiceFootnote, TableChoiceRow, type EntryTableChoice } from '../match/MatchEntryNotice';
import { useThemeColors } from '../../theme/colors';
import { palette } from '../../theme/tokens';

interface Props {
  table: EntryTableChoice;
  language: 'en' | 'es';
  onDone: () => void;
  /** Back (Android) or Escape (web). */
  onDismiss: () => void;
}

export function TableNoticeSheet({ table, language, onDone, onDismiss }: Props) {
  const c = useThemeColors();
  const insets = useSafeAreaInsets();
  const { i18n } = useTranslation();
  const done = i18n.getFixedT(language, 'chat')('tableVisibility.done');
  return (
    <AppModal visible transparent animationType="slide" onRequestClose={onDismiss} statusBarTranslucent>
      <View style={styles.overlay}>
        <View testID="table-notice-sheet" style={[styles.sheet, { backgroundColor: c.bgSurface, borderTopColor: c.borderSubtle, paddingBottom: Math.max(24, insets.bottom + 12) }]}>
          <EntryCard>
            <TableChoiceRow table={table} language={language} />
          </EntryCard>
          <TableChoiceFootnote language={language} />
          <Pressable
            testID="table-notice-done"
            onPress={onDone}
            accessibilityRole="button"
            style={({ pressed }) => [styles.button, { backgroundColor: c.brandFill, opacity: pressed ? 0.82 : 1 }]}
          >
            <Text style={[styles.buttonLabel, { color: palette.onBrand }]}>{done}</Text>
          </Pressable>
        </View>
      </View>
    </AppModal>
  );
}

const styles = StyleSheet.create({
  overlay: { flex: 1, justifyContent: 'flex-end', backgroundColor: palette.scrimMedium },
  sheet: { borderTopLeftRadius: 20, borderTopRightRadius: 20, borderTopWidth: 1, paddingHorizontal: 24, paddingTop: 20, gap: 12 },
  button: { minHeight: 50, borderRadius: 14, alignItems: 'center', justifyContent: 'center', paddingVertical: 14 },
  buttonLabel: { fontSize: 16, fontWeight: '700' },
});
