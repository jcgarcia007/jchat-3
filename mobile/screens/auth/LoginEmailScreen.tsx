/**
 * JChat 3.0 — Login, email step ("boleto" design).
 *
 * Same sign-in logic as before (signInWithPassword, hCaptcha token requested at submit, translated
 * errors via toUserMessage); only the presentation changed. Sign-in success is handled by
 * AuthContext (onAuthStateChange), so there is no explicit navigation here.
 */

import React, { useRef, useState } from 'react';
import { Pressable, StyleSheet, View } from 'react-native';
import { useNavigation } from '@react-navigation/native';
import { useRegistrationEntry } from '../../hooks/useRegistrationEntry';
import { useTranslation } from 'react-i18next';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';
import { IconArrowLeft, IconEye, IconEyeOff } from '@tabler/icons-react-native';

import { ticket } from '../../theme/ticket';
import { useLoginFonts } from '../../theme/loginFonts';
import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { toUserMessage } from '../../utils/errors';
import { useCaptcha, captchaErrorI18nKeys } from '../../services/captcha';
import { isCaptchaRejection, reportCaptchaRejection } from '../../services/captchaReport';
import type { AuthStackParamList } from '../../navigation/AppNavigator';
import { TicketPlaceholder, TicketShell } from '../../components/auth/TicketShell';
import { TicketHeader } from '../../components/auth/TicketHeader';
import { EntryVenueCard } from '../../components/auth/EntryVenueCard';
import { TicketPerforation } from '../../components/auth/TicketPerforation';
import { TicketTitle } from '../../components/auth/TicketReveal';
import { showAlert } from '../../utils/dialog';
import AppText from '../../components/common/AppText';
import FormField, { type FormFieldPalette } from '../../components/common/FormField';
import { controlMinHeight, sectionGap, space } from '../../theme/spacing';

type Nav = NativeStackNavigationProp<AuthStackParamList, 'LoginEmail'>;

const PHOTO_FRACTION = 0.3;

const fieldPalette: FormFieldPalette = {
  label: ticket.ticketInkMuted,
  text: ticket.ticketInk,
  placeholder: ticket.ticketInkMuted,
  background: ticket.ticketField,
  border: ticket.ticketFieldBorder,
  error: ticket.ticketError,
};

export default function LoginEmailScreen() {
  const navigation = useNavigation<Nav>();
  const openRegistration = useRegistrationEntry(() => navigation.navigate('RegisterStep1'));
  const { t } = useTranslation('auth');
  const fontsReady = useLoginFonts();
  // hCaptcha (D-38): token pedido en el submit; `CaptchaGate` se monta abajo.
  const { captchaEnabled, getCaptchaToken, CaptchaGate } = useCaptcha();

  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [loading, setLoading] = useState(false);

  // The latest typed / pasted value, written the moment the field reports it: pressing Return right after a paste submits through a handler
  // created in an earlier render, whose `email` / `password` state is still the old one ("Missing fields" with a full form — H-082).
  const emailRef = useRef('');
  const passwordRef = useRef('');

  async function handleSignIn() {
    const trimmedEmail = emailRef.current.trim();
    const trimmedPassword = passwordRef.current.trim();

    if (!trimmedEmail || !trimmedPassword) {
      showAlert(t('login.alerts.missingFieldsTitle'), t('login.alerts.missingFieldsMessage'));
      return;
    }
    if (!isSupabaseConfigured) {
      showAlert(t('login.alerts.notConfiguredTitle'), t('login.alerts.notConfiguredMessage'));
      return;
    }

    setLoading(true);

    // hCaptcha (D-38): obtener token JUSTO antes del intento (uso único, expira).
    // Kill-switch (sin sitekey): captchaEnabled=false → se procede sin token.
    let captchaToken: string | null = null;
    if (captchaEnabled) {
      try {
        captchaToken = await getCaptchaToken();
      } catch (err) {
        // Expiración / timeout / red / no disponible / ocupado: mensaje según el código.
        setLoading(false);
        const { titleKey, messageKey } = captchaErrorI18nKeys(err);
        showAlert(t(titleKey), t(messageKey));
        return;
      }
      if (captchaToken === null) {
        // Usuario canceló: no llamar a Supabase sin token.
        setLoading(false);
        showAlert(t('captcha.cancelledTitle'), t('captcha.cancelledMessage'));
        return;
      }
    }

    const { error } = await supabase.auth.signInWithPassword({
      email: trimmedEmail,
      password: trimmedPassword,
      options: { captchaToken: captchaToken ?? undefined },
    });
    setLoading(false);

    if (error) {
      // AuthContext session listener handles successful sign-in automatically.
      // Tras cualquier intento el token queda quemado: el próximo pide uno nuevo.
      if (isCaptchaRejection(error)) {
        // OTA-1: the server wanted a token. Leave a trace (where the sitekey came from, token sent or not) and say it clearly.
        reportCaptchaRejection('login', error, captchaToken !== null);
        showAlert(t('captcha.errorTitle'), t('captcha.errorMessage'));
        return;
      }
      showAlert(
        t('login.alerts.signInFailedTitle'),
        toUserMessage(error, 'auth:login.alerts.signInErrorMessage'),
      );
    }
  }

  if (!fontsReady) return <TicketPlaceholder photoFraction={PHOTO_FRACTION} />;

  const backButton = (
    <Pressable
      onPress={() => navigation.goBack()}
      style={styles.back}
      accessibilityRole="button"
      accessibilityLabel={t('ticket.back')}
    >
      <IconArrowLeft size={22} color={ticket.ticketPillText} strokeWidth={2} />
    </Pressable>
  );

  return (
    <TicketShell photoFraction={PHOTO_FRACTION} overlap={56} leftSlot={backButton}>
      {/* hCaptcha (D-38): invisible; renderiza null salvo cuando el reto está activo. */}
      {CaptchaGate}
      <TicketHeader />
      <EntryVenueCard variant="ticket" />
      <TicketTitle text={t('ticket.emailTitle')} />

      <FormField
        first
        containerStyle={styles.firstField}
        label={t('ticket.emailLabel')}
        palette={fieldPalette}
        labelFamily="mono"
        textFamily="text"
        value={email}
        onChangeText={(value) => { emailRef.current = value; setEmail(value); }}
        placeholder={t('ticket.emailPlaceholder')}
        keyboardType="email-address"
        autoCapitalize="none"
        autoCorrect={false}
        autoComplete="email"
        textContentType="emailAddress"
        returnKeyType="next"
        accessibilityLabel={t('login.emailA11y')}
      />

      <FormField
        label={t('ticket.passwordLabel')}
        palette={fieldPalette}
        labelFamily="mono"
        textFamily="text"
        value={password}
        onChangeText={(value) => { passwordRef.current = value; setPassword(value); }}
        placeholder={t('ticket.passwordPlaceholder')}
        secureTextEntry={!showPassword}
        autoCapitalize="none"
        autoCorrect={false}
        textContentType="password"
        returnKeyType="done"
        onSubmitEditing={handleSignIn}
        accessibilityLabel={t('login.passwordA11y')}
        right={
          <Pressable
            onPress={() => setShowPassword((v) => !v)}
            style={styles.eye}
            accessibilityRole="button"
            accessibilityLabel={showPassword ? t('login.hidePassword') : t('login.showPassword')}
          >
            {showPassword ? (
              <IconEyeOff size={20} color={ticket.ticketInkMuted} strokeWidth={1.75} />
            ) : (
              <IconEye size={20} color={ticket.ticketInkMuted} strokeWidth={1.75} />
            )}
          </Pressable>
        }
      />

      <Pressable
        onPress={() => navigation.navigate('ForgotPassword')}
        style={styles.forgot}
        accessibilityRole="button"
        accessibilityLabel={t('ticket.forgot')}
      >
        <AppText variant="body" family="textBold" color={ticket.ticketButton}>{t('ticket.forgot')}</AppText>
      </Pressable>

      <Pressable
        onPress={handleSignIn}
        disabled={loading}
        style={[styles.primary, loading && styles.primaryDisabled]}
        accessibilityRole="button"
        accessibilityState={{ disabled: loading, busy: loading }}
        accessibilityLabel={t('ticket.signIn')}
      >
        <AppText variant="button" family="textXBold" color={ticket.ticketButtonText}>
          {loading ? t('ticket.signingIn') : t('ticket.signIn')}
        </AppText>
      </Pressable>

      <TicketPerforation />

      <View style={styles.newHere}>
        <AppText variant="body" family="text" color={ticket.ticketInkMuted}>{t('ticket.newHere')} </AppText>
        <Pressable
          onPress={openRegistration}
          hitSlop={{ top: 12, bottom: 12, left: 8, right: 8 }}
          accessibilityRole="button"
          accessibilityLabel={t('ticket.createAccount')}
        >
          <AppText variant="body" family="textBold" color={ticket.ticketButton}>{t('ticket.createAccount')}</AppText>
        </Pressable>
      </View>
    </TicketShell>
  );
}

const styles = StyleSheet.create({
  back: {
    width: 44,
    height: 44,
    borderRadius: 22,
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: ticket.ticketBackBg,
  },
  firstField: { marginTop: sectionGap },
  eye: { width: controlMinHeight, minHeight: controlMinHeight, alignItems: 'center', justifyContent: 'center' },
  forgot: { alignSelf: 'flex-end', minHeight: controlMinHeight, justifyContent: 'center' },
  primary: {
    minHeight: 56,
    paddingVertical: space.sm,
    borderRadius: 14,
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: ticket.ticketButton,
  },
  primaryDisabled: { opacity: 0.6 },
  newHere: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', minHeight: controlMinHeight },
});
