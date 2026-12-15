/**
 * JChat 3.0 — the small sheet "Your name at {venue}" (migration 301): my name, my username or a nickname for this venue.
 * Errors are written under the field, never as alerts; the sheet stays open until the server accepted the choice.
 */

import React, { useEffect, useMemo, useState } from 'react';
import { KeyboardAvoidingView, Pressable, ScrollView, StyleSheet, Text, TextInput, useWindowDimensions, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { IconCircle, IconCircleDot } from '@tabler/icons-react-native';

import { AppModal } from '../common/AppModal';
import { Spinner } from '../common/Spinner';
import { saveVenueIdentity } from '../../services/venueNames';
import { useThemeColors } from '../../theme/colors';
import { palette } from '../../theme/tokens';
import { initialMode, limitNickname, nicknameLength, NICKNAME_MAX, type IdentityError, type VenueIdentity, type VenueNameMode } from '../../utils/venueNames';

interface Props {
  visible: boolean;
  businessId: string;
  venueName: string;
  identity: VenueIdentity;
  /** My profile name, shown beside "My name". */
  profileName: string | null;
  language: 'en' | 'es';
  onClose: () => void;
}

export function VenueNameSheet({ visible, businessId, venueName, identity, profileName, language, onClose }: Props) {
  const c = useThemeColors();
  const insets = useSafeAreaInsets();
  const { fontScale } = useWindowDimensions();
  const { i18n } = useTranslation();
  const t = useMemo(() => i18n.getFixedT(language, 'chat'), [i18n, language]);
  const [mode, setMode] = useState<VenueNameMode>(() => initialMode(identity));
  const [nickname, setNickname] = useState(identity.nickname ?? '');
  const [error, setError] = useState<IdentityError | null>(null);
  const [saving, setSaving] = useState(false);

  // every opening starts from what the server says (not from what was typed last time)
  useEffect(() => {
    if (!visible) return;
    setMode(initialMode(identity));
    setNickname(identity.nickname ?? '');
    setError(null);
    setSaving(false);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [visible]);

  // `typed`: the keyboard's return key sends the field's own text, which may be ahead of the state.
  const done = async (typed: string = nickname) => {
    if (saving) return;
    setSaving(true);
    setError(null);
    const result = await saveVenueIdentity(businessId, mode, mode === 'nickname' ? typed : null);
    setSaving(false);
    if ('error' in result) setError(result.error);
    else onClose();
  };

  const errorText = !error ? null
    : error.kind === 'taken' ? t('venueName.errorTaken')
    : error.kind === 'not_allowed' ? t('venueName.errorNotAllowed')
    : error.kind === 'too_soon' ? t('venueName.errorTooSoon', { count: error.minutes })
    : error.kind === 'empty' ? t('venueName.errorEmpty')
    : t('venueName.errorUnknown');

  const options: { key: VenueNameMode; label: string; value: string | null }[] = [
    { key: 'name', label: t('venueName.optionName'), value: profileName },
    { key: 'username', label: t('venueName.optionUsername'), value: identity.username ? `@${identity.username}` : null },
    { key: 'nickname', label: t('venueName.optionNickname'), value: null },
  ];

  return (
    <AppModal visible={visible} transparent animationType="slide" onRequestClose={onClose} statusBarTranslucent>
      <KeyboardAvoidingView behavior="padding" style={styles.overlay}>
        <Pressable accessible={false} accessibilityRole="none" style={styles.backdrop} onPress={onClose} />
        {/* key: see the entry sheet; what was typed lives above this View and stays. */}
        <View key={`venue-name-${fontScale}`} testID="venue-name-sheet" style={[styles.sheet, { backgroundColor: c.bgSurface, borderTopColor: c.borderSubtle, paddingBottom: Math.max(20, insets.bottom + 8) }]}>
          <ScrollView keyboardShouldPersistTaps="handled" style={styles.scroll} contentContainerStyle={styles.content} showsVerticalScrollIndicator={false}>
            <Text accessibilityRole="header" style={[styles.title, { color: c.textPrimary }]}>{t('venueName.title', { venue: venueName })}</Text>
            <Text style={[styles.subtitle, { color: c.textSecondary }]}>{t('venueName.subtitle')}</Text>
            {identity.clash && identity.nickname ? (
              <Text testID="venue-name-clash" style={[styles.error, { color: c.dangerText }]}>{t('venueName.clash', { nickname: identity.nickname })}</Text>
            ) : null}
            <View accessibilityRole="radiogroup">
              {options.map((option) => {
                const active = mode === option.key;
                const Mark = active ? IconCircleDot : IconCircle;
                return (
                  <Pressable
                    key={option.key}
                    testID={`venue-name-option-${option.key}`}
                    onPress={() => { setMode(option.key); setError(null); }}
                    accessibilityRole="radio"
                    accessibilityState={{ selected: active }}
                    style={[styles.option, { borderBottomColor: c.borderSubtle }]}
                  >
                    <Mark size={20} color={active ? c.brandText : c.textSecondary} />
                    <Text style={[styles.optionLabel, { color: c.textPrimary }]}>{option.label}</Text>
                    {option.value ? <Text style={[styles.optionValue, { color: c.textSecondary }]} numberOfLines={1}>{option.value}</Text> : null}
                  </Pressable>
                );
              })}
            </View>
            {mode === 'nickname' ? (
              <View style={styles.field}>
                <View style={[styles.inputBox, { borderColor: errorText ? c.dangerText : c.borderSubtle, backgroundColor: c.bgElevated }]}>
                  <TextInput
                    testID="venue-name-input"
                    value={nickname}
                    onChangeText={(value) => { setNickname(limitNickname(value)); setError(null); }}
                    placeholder={t('venueName.placeholder')}
                    placeholderTextColor={c.textSecondary}
                    accessibilityLabel={t('venueName.optionNickname')}
                    autoCorrect={false}
                    returnKeyType="done"
                    onSubmitEditing={(event) => void done(limitNickname(event.nativeEvent.text))}
                    style={[styles.input, { color: c.textPrimary }]}
                  />
                  <Text style={[styles.counter, { color: c.textSecondary }]}>{`${nicknameLength(nickname)}/${NICKNAME_MAX}`}</Text>
                </View>
                <Text style={[styles.help, { color: c.textSecondary }]}>{t('venueName.help')}</Text>
              </View>
            ) : null}
            {errorText ? (
              <Text testID="venue-name-error" accessibilityLiveRegion="polite" style={[styles.error, { color: c.dangerText }]}>{errorText}</Text>
            ) : null}
          </ScrollView>
          <Pressable
            testID="venue-name-done"
            onPress={() => void done()}
            disabled={saving}
            accessibilityRole="button"
            accessibilityState={{ busy: saving }}
            style={({ pressed }) => [styles.button, { backgroundColor: c.brandFill, opacity: pressed || saving ? 0.7 : 1 }]}
          >
            {saving ? <Spinner size="small" color={palette.onBrand} /> : <Text style={[styles.buttonLabel, { color: palette.onBrand }]}>{t('venueName.done')}</Text>}
          </Pressable>
        </View>
      </KeyboardAvoidingView>
    </AppModal>
  );
}

const styles = StyleSheet.create({
  overlay: { flex: 1, justifyContent: 'flex-end', backgroundColor: palette.scrimMedium },
  backdrop: { flex: 1 },
  sheet: { borderTopLeftRadius: 20, borderTopRightRadius: 20, borderTopWidth: 1, paddingHorizontal: 20, paddingTop: 18, gap: 12, maxHeight: '88%' },
  scroll: { flexGrow: 0, flexShrink: 1 },
  content: { gap: 10 },
  title: { fontSize: 18, fontWeight: '800' },
  subtitle: { fontSize: 13, lineHeight: 18 },
  option: { flexDirection: 'row', alignItems: 'center', gap: 10, minHeight: 50, borderBottomWidth: StyleSheet.hairlineWidth },
  optionLabel: { fontSize: 15, fontWeight: '600', flexShrink: 1 },
  optionValue: { flex: 1, textAlign: 'right', fontSize: 13 },
  field: { gap: 6 },
  inputBox: { flexDirection: 'row', alignItems: 'center', gap: 8, borderWidth: 1, borderRadius: 12, paddingHorizontal: 12, minHeight: 48 },
  input: { flex: 1, fontSize: 16, paddingVertical: 10 },
  counter: { fontSize: 12 },
  help: { fontSize: 12, lineHeight: 17 },
  error: { fontSize: 13, lineHeight: 18, fontWeight: '600' },
  button: { minHeight: 50, borderRadius: 14, alignItems: 'center', justifyContent: 'center', paddingVertical: 14 },
  buttonLabel: { fontSize: 16, fontWeight: '700' },
});
