/**
 * JChat 3.0 — the body of the chat's pre-entry sheet (compact sheet, E1)
 *
 *  1. ONE card with switch rows: "Show my table" (only when the person came in through a table) and "Take part in games" (only where
 *     the venue has a game). Without rows there is no card.
 *  2. The safety points, in full: they are about the chat, so they are always there; the "erased" one is about Match only.
 *  3. The safety guide (open the first time at a venue with games). The legal links are EntryLegalLine, placed by the screen next to Enter.
 * ONE switch for games (users.settings.gamesEnabled), for Match and Truth or Dare at every venue; it can also be changed in Settings.
 * The ES / EN selector (top-right of the venue-name row, in ChatRoomScreen) changes ONLY the texts of the sheet; this block receives its language.
 * Presentational: state and persistence live in ChatRoomScreen. It does not scroll by itself: the sheet's scroll view does.
 */

import React, { useMemo, useState } from 'react';
import { Linking, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { IconBan, IconCamera, IconDeviceGamepad2, IconEye, IconLifebuoy, IconMapPin, IconShieldCheck, IconTrash } from '@tabler/icons-react-native';

import { useThemeColors } from '../../theme/colors';
import { palette } from '../../theme/tokens';
import { ThemedSwitch } from '../common/ThemedSwitch';
import { legalUrl } from '../../utils/legalLinks';
import { tableText } from '../../utils/tableLabel';


/** Safety guide: section key → number of bullet items (texts in match.json entry.guide). */
const GUIDE_SECTIONS = [
  { key: 'visible', count: 2 },
  { key: 'erased', count: 3 },
  { key: 'care', count: 4 },
  { key: 'wrong', count: 3 },
  { key: 'data', count: 2 },
] as const;

/** The six key points, in order, each with its icon (texts in match.json entry.points). */
const POINTS = [
  { key: 'here', Icon: IconEye },
  { key: 'adults', Icon: IconShieldCheck },
  { key: 'erased', Icon: IconTrash },
  { key: 'block', Icon: IconBan },
  { key: 'screenshots', Icon: IconCamera },
  { key: 'help', Icon: IconLifebuoy },
] as const;

type SheetLanguage = 'en' | 'es';

/** The table the person came in through, and the switch for showing it. */
export interface EntryTableChoice {
  label: string;
  on: boolean;
  onChange: (value: boolean) => void;
}

interface MatchEntryNoticeProps {
  /** First time at this venue → the safety guide starts open. */
  full: boolean;
  matchAvailable: boolean;
  todAvailable: boolean;
  gamesEnabled: boolean;
  onGamesEnabledChange: (value: boolean) => void;
  table: EntryTableChoice | null;
  /** The sheet's language (chosen with the selector; starts as the app's language). */
  language: SheetLanguage;
}

interface SwitchRowProps {
  Icon: typeof IconEye;
  testID?: string;
  label: string;
  hint?: string;
  value: boolean;
  disabled?: boolean;
  onChange: (value: boolean) => void;
}

function SwitchRow({ Icon, testID, label, hint, value, disabled, onChange }: SwitchRowProps) {
  const c = useThemeColors();
  return (
    // ONE control per row: the Switch (role switch, label, hint, checked). The row only widens the tap target for
    // sighted users (accessible={false}: it is not a second control for screen readers / axe — no nested controls).
    <Pressable
      onPress={() => !disabled && onChange(!value)}
      accessible={false}
      style={styles.switchRow}
    >
      <Icon size={20} color={c.brandText} />
      <View style={styles.switchTexts}>
        {/* Disabled = the dimmer textTertiary (still >= 4.5:1), not opacity 0.5, which dropped it to ~2.5:1. */}
        <Text style={[styles.switchLabel, { color: disabled ? c.textTertiary : c.textPrimary }]}>{label}</Text>
        {hint ? <Text style={[styles.switchHint, { color: disabled ? c.textTertiary : c.textSecondary }]}>{hint}</Text> : null}
      </View>
      <ThemedSwitch
        // RN aligns the iOS Switch to the top of its row by default.
        style={styles.switchControl}
        testID={testID}
        value={value}
        disabled={disabled}
        onValueChange={onChange}
        trackColor={{ false: c.borderSubtle, true: c.brand }}
        accessibilityLabel={label}
        accessibilityHint={hint}
      />
    </Pressable>
  );
}

/** "Show my table": the same row in the entry sheet and in the one-time sheet. */
export function TableChoiceRow({ table, language }: { table: EntryTableChoice; language: SheetLanguage }) {
  const { i18n } = useTranslation();
  const chatT = useMemo(() => i18n.getFixedT(language, 'chat'), [i18n, language]);
  const name = tableText(table.label, (label) => chatT('tableVisibility.tableName', { label }));
  return (
    <SwitchRow
      Icon={IconMapPin}
      testID="entry-show-table"
      label={chatT('tableVisibility.title')}
      hint={chatT(table.on ? 'tableVisibility.on' : 'tableVisibility.off', { table: name })}
      value={table.on}
      onChange={table.onChange}
    />
  );
}

/** The line under the card (and in the one-time sheet). */
export function TableChoiceFootnote({ language }: { language: SheetLanguage }) {
  const c = useThemeColors();
  const { i18n } = useTranslation();
  const chatT = useMemo(() => i18n.getFixedT(language, 'chat'), [i18n, language]);
  return <Text style={[styles.cardNote, { color: c.textSecondary }]}>{chatT('tableVisibility.changeLater')}</Text>;
}

/** The card around the switch rows. */
export function EntryCard({ children }: { children: React.ReactNode }) {
  const c = useThemeColors();
  return <View style={[styles.switchBlock, { borderColor: c.borderSubtle, backgroundColor: c.bgElevated }]}>{children}</View>;
}

/** ES | EN selector: two small buttons, the active one filled. */
export function LanguageSelector({ value, onChange, label }: { value: SheetLanguage; onChange: (next: SheetLanguage) => void; label: string }) {
  const c = useThemeColors();
  return (
    <View accessibilityRole="radiogroup" accessibilityLabel={label} style={[styles.langBox, { borderColor: c.borderSubtle }]}>
      {(['es', 'en'] as const).map((code) => {
        const active = code === value;
        return (
          <Pressable
            key={code}
            testID={`entry-lang-${code}`}
            onPress={() => onChange(code)}
            accessibilityRole="radio"
            accessibilityState={{ selected: active }}
            accessibilityLabel={code === 'es' ? 'Español' : 'English'}
                        style={[styles.langBtn, active && { backgroundColor: c.brandFill }]}
          >
            <Text style={[styles.langText, { color: active ? palette.onBrand : c.textSecondary }]}>{code.toUpperCase()}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

/** "By entering you accept our Terms and Privacy", in the sheet's language. It sits with the fine print next to Enter (E6). */
export function EntryLegalLine({ language }: { language: SheetLanguage }) {
  const c = useThemeColors();
  const { i18n } = useTranslation();
  const t = useMemo(() => i18n.getFixedT(language, 'match'), [i18n, language]);
  return (
    <Text testID="entry-legal" style={[styles.legal, { color: c.textSecondary }]}>
      {t('entry.legalPrefix')}{' '}
      <Text
        style={{ color: c.brandText, textDecorationLine: 'underline' }}
        accessibilityRole="link"
        onPress={() => void Linking.openURL(legalUrl('terms', language))}
      >
        {t('entry.terms')}
      </Text>{' '}
      {t('entry.legalAnd')}{' '}
      <Text
        style={{ color: c.brandText, textDecorationLine: 'underline' }}
        accessibilityRole="link"
        onPress={() => void Linking.openURL(legalUrl('privacy', language))}
      >
        {t('entry.privacy')}
      </Text>
    </Text>
  );
}

export function MatchEntryNotice({ full, matchAvailable, todAvailable, gamesEnabled, onGamesEnabledChange, table, language }: MatchEntryNoticeProps) {
  const c = useThemeColors();
  const { i18n } = useTranslation();
  // Fixed to the sheet's language (chosen by the selector in ChatRoomScreen's title row): never touches i18n.language.
  const t = useMemo(() => i18n.getFixedT(language, 'match'), [i18n, language]);
  // null = the person has not opened or closed it: it follows `full`, which is known a moment after the sheet appears.
  const [guideChoice, setGuideOpen] = useState<boolean | null>(null);
  const gamesAvailable = matchAvailable || todAvailable;
  // Open by itself only the first time at a venue with games: without games the sheet stays short and the guide is one tap away.
  const guideOpen = guideChoice ?? (full && gamesAvailable);

  return (
    <View style={styles.content}>
      {(table || gamesAvailable) && (
        <View style={styles.cardWrap}>
          <EntryCard>
            {table ? <TableChoiceRow table={table} language={language} /> : null}
            {table && gamesAvailable ? <View style={[styles.cardRule, { backgroundColor: c.borderSubtle }]} /> : null}
            {/* The one games switch: Match and Truth or Dare */}
            {gamesAvailable ? (
              <SwitchRow
                Icon={IconDeviceGamepad2}
                label={t('entry.gamesGlobal')}
                hint={t('entry.gamesGlobalHint')}
                value={gamesEnabled}
                onChange={onGamesEnabledChange}
              />
            ) : null}
          </EntryCard>
          {table ? <TableChoiceFootnote language={language} /> : null}
        </View>
      )}

      {/* Safety points: about the chat, always visible; "erased" speaks of likes and matches, so only with Match */}
      <View style={styles.points}>
        {POINTS.filter(({ key }) => key !== 'erased' || matchAvailable).map(({ key, Icon }) => (
          <View key={key} style={styles.pointRow}>
            <Icon size={20} color={c.brandText} />
            <View style={styles.pointTexts}>
              <Text style={[styles.pointTitle, { color: c.textPrimary }]}>{t(`entry.points.${key}.title`)}</Text>
              <Text style={[styles.pointText, { color: c.textSecondary }]}>{t(`entry.points.${key}.body`)}</Text>
            </View>
          </View>
        ))}
      </View>

      {/* Safety guide: general, so always here (only its Match line depends on Match) */}
      {!(full && gamesAvailable) && (
        <Pressable
          onPress={() => setGuideOpen(!guideOpen)}
          accessibilityRole="button"
          accessibilityState={{ expanded: guideOpen }}
          style={styles.guideToggle}
        >
          <Text style={[styles.guideToggleText, { color: c.brandText }]}>
            {guideOpen ? t('entry.hideGuide') : t('entry.seeGuide')}
          </Text>
        </Pressable>
      )}
      {guideOpen && (
        <View style={[styles.guideBox, { borderColor: c.borderSubtle, backgroundColor: c.bgElevated }]}>
          <Text style={[styles.guideTitle, { color: c.textPrimary }]}>{t('entry.guideTitle')}</Text>
          <ScrollView nestedScrollEnabled style={styles.guideScroll} showsVerticalScrollIndicator>
            {GUIDE_SECTIONS.map(({ key, count }) => (
              <View key={key} style={styles.guideSection}>
                <Text style={[styles.guideSectionTitle, { color: c.textPrimary }]}>
                  {t(`entry.guide.${key}.title`)}
                </Text>
                {Array.from({ length: count }, (_, i) => `i${i + 1}`).filter((item) => key !== 'erased' || item !== 'i1' || matchAvailable).map((item) => (
                  <Text
                    key={item}
                    style={[styles.guideSectionBody, { color: c.textSecondary }, key === 'data' && item === 'i2' ? { textDecorationLine: 'underline' } : null]}
                    accessibilityRole={key === 'data' && item === 'i2' ? 'link' : undefined}
                    onPress={key === 'data' && item === 'i2' ? () => void Linking.openURL(legalUrl('privacy', language)) : undefined}
                  >
                    {'• '}
                    {t(`entry.guide.${key}.${item}`)}
                  </Text>
                ))}
              </View>
            ))}
          </ScrollView>
        </View>
      )}

    </View>
  );
}

const styles = StyleSheet.create({
  content: { gap: 14, paddingBottom: 4 },
  cardWrap: { gap: 6 },
  cardRule: { height: StyleSheet.hairlineWidth },
  cardNote: { fontSize: 12, lineHeight: 16, textAlign: 'center' },
  langBox: { flexDirection: 'row', borderWidth: 1, borderRadius: 999, overflow: 'hidden' },
  langBtn: { minWidth: 44, minHeight: 44, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 10 },
  langText: { fontSize: 12, fontWeight: '800' },
  points: { gap: 10 },
  pointRow: { flexDirection: 'row', alignItems: 'flex-start', gap: 10 },
  pointTexts: { flex: 1, gap: 1 },
  pointTitle: { fontSize: 14, fontWeight: '700' },
  pointText: { fontSize: 13, lineHeight: 18 },
  switchBlock: { borderWidth: 1, borderRadius: 14, paddingHorizontal: 14 },
  switchRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 12,
    minHeight: 56,
    paddingVertical: 8,
  },
  switchControl: { alignSelf: 'center' },
  switchTexts: { flex: 1, gap: 2 },
  switchLabel: { fontSize: 15, fontWeight: '600' },
  switchHint: { fontSize: 12, lineHeight: 16 },
  guideToggle: { alignSelf: 'center', minHeight: 44, justifyContent: 'center' },
  guideToggleText: { fontSize: 14, fontWeight: '600' },
  guideBox: { borderWidth: 1, borderRadius: 14, padding: 14, gap: 8 },
  guideTitle: { fontSize: 14, fontWeight: '700' },
  guideScroll: { maxHeight: 160 },
  guideSection: { marginBottom: 10 },
  guideSectionTitle: { fontSize: 13, fontWeight: '700' },
  guideSectionBody: { fontSize: 13, lineHeight: 18, marginTop: 2 },
  legal: { fontSize: 12, lineHeight: 17, textAlign: 'center' },
});
