/**
 * JChat 3.0 — Auth context (Stage 1 prerequisite, replaces Task 0.7 useAuthStub)
 *
 * Wraps Supabase auth session. `isAuthenticated` is derived from a live session.
 * Screens consume this via `useAuth()`.
 */

import React, {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import type { Session, User } from '@supabase/supabase-js';
import * as Linking from 'expo-linking';
import { classifyAuthUrl } from '../utils/authUrl';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { supabase } from '../services/supabase';
import { isBiometricEnabled } from '../services/biometric';
import { fetchAgeConfirmed } from '../services/age';
import { clearLanguageChoice, getLanguageChoice } from '../services/languageChoice';
import { updateMyLanguage } from '../services/userSettings';
import i18n, { changeAppLanguage } from '../i18n';
import type { SupportedLanguage } from '../i18n';
import { showAlert } from '../utils/dialog';
import { setMonitoringUser } from '../services/monitoring';
import { clearReviewModeCache } from '../services/reviewMode';
import { adoptMetadataEntry } from '../services/venueEntry';
import { clearRoomView } from '../services/roomViews';

/** Server-side 18+ confirmation state of the signed-in user. */
export type AgeStatus = 'loading' | 'confirmed' | 'required' | 'error';

interface AuthContextValue {
  session: Session | null;
  user: User | null;
  loading: boolean;
  isAuthenticated: boolean;
  /**
   * True when a RESTORED session must pass the biometric gate before entering
   * the app. Set only on cold start (never on a fresh login / background return).
   */
  locked: boolean;
  /** Clear the biometric gate (called by LockScreen after a successful Face ID). */
  unlock: () => void;
  /**
   * True right after a FRESH sign-in in this app session (not cold-start restore).
   * Used to offer the post-login biometric enrollment prompt once.
   */
  justSignedIn: boolean;
  /** Clear the fresh-sign-in signal (called once the enrollment prompt has been handled). */
  clearJustSignedIn: () => void;
  /** True while a verified OTP recovery session is isolated from the normal app. */
  isRecovering: boolean;
  /** Persist recovery intent before verifyOtp creates its authenticated session. */
  beginRecovery: () => Promise<void>;
  /** Clear the recovery state after saving or cancelling. */
  clearRecovery: () => Promise<void>;
  /**
   * 18+ gate. The app (tabs) must NOT render unless this is 'confirmed':
   * 'required' = users.age_confirmed_at is null; 'error' = could not read it
   * (fail closed — the gate shows "Retry").
   */
  ageStatus: AgeStatus;
  /** Re-read users.age_confirmed_at (after confirm_age, or on Retry). */
  refreshAge: () => Promise<void>;
  /** Keep the gate in 'loading' while a sign-up flow calls confirm_age itself. */
  holdAgeGate: (hold: boolean) => void;
  signOut: () => Promise<void>;
}

const AuthContext = createContext<AuthContextValue | undefined>(undefined);
const RECOVERY_PENDING_KEY = 'jchat.recovery_pending';

export function AuthProvider({ children }: { children: React.ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  // Error monitoring knows the user by ID only (never e-mail / name); cleared on sign-out.
  useEffect(() => setMonitoringUser(session?.user?.id ?? null), [session?.user?.id]);
  // Review mode: the list of venues the server lets this person into belongs to ONE account; sign-in, sign-out or another account forgets it.
  // A LAYOUT effect on purpose: it runs before every child's passive effect, so the new account's first ask is never dropped by this clear.
  useLayoutEffect(() => { clearReviewModeCache(); }, [session?.user?.id]);
  const [loading, setLoading] = useState(true);
  const [locked, setLocked] = useState(false);
  const [justSignedIn, setJustSignedIn] = useState(false);
  const [isRecovering, setIsRecovering] = useState(false);
  // Age state is keyed by user id so a stale value can never leak across accounts.
  const [ageState, setAgeState] = useState<{ userId: string; status: AgeStatus } | null>(null);
  const [ageHold, setAgeHold] = useState(false);
  // True once the initial getSession has resolved. Guards justSignedIn so that
  // startup events ('INITIAL_SESSION' or a restore that fires 'SIGNED_IN' in some
  // versions) don't look like a fresh login.
  const initializedRef = useRef(false);

  useEffect(() => {
    let mounted = true;

    // Intercepts sign-up / email-change confirmation links. Password recovery no
    // longer uses links; the user enters the emailed OTP inside the app instead.
    async function handleAuthUrl(url: string) {
      const action = classifyAuthUrl(url);
      if (action.kind === 'ignore') return;
      let ok = false;
      if (action.kind === 'exchange') {
        // Never replace a session that is already open: a confirmation link is for a sign-up this device started while
        // signed out, so an open session means the link is not for this flow (and PKCE would otherwise swap accounts).
        const { data } = await supabase.auth.getSession();
        if (!data.session) {
          // PKCE: only works on the device that started the sign-up (needs its code verifier).
          const { error } = await supabase.auth.exchangeCodeForSession(action.code);
          ok = !error;
        }
      }
      // 'rejected' (tokens in the URL, no code) falls through to the error notice; nothing is ever set from a URL.
      if (!mounted) return;
      if (ok) {
        showAlert(i18n.t('auth:confirmEmail.successTitle'), i18n.t('auth:confirmEmail.successMessage'));
      } else {
        showAlert(i18n.t('auth:confirmEmail.errorTitle'), i18n.t('auth:confirmEmail.errorMessage'));
      }
    }

    // Cold start: a persisted recovery flag means the app closed before the user
    // saved a new password. Discard that recovery session before showing any UI.
    void (async () => {
      const recoveryPending = await AsyncStorage.getItem(RECOVERY_PENDING_KEY);
      const { data } = await supabase.auth.getSession();
      if (!mounted) return;

      if (recoveryPending === '1') {
        if (data.session) {
          const { error } = await supabase.auth.signOut({ scope: 'local' });
          if (error) {
            // Never expose the normal app if local cleanup could not be confirmed.
            // Keep the persisted barrier and recovery UI so Cancel can retry.
            console.warn('[AuthContext] recovery session cleanup failed:', error.message);
            if (!mounted) return;
            setSession(data.session);
            setIsRecovering(true);
            setLocked(false);
            setLoading(false);
            initializedRef.current = true;
            return;
          }
        }
        await AsyncStorage.removeItem(RECOVERY_PENDING_KEY);
        if (!mounted) return;
        setSession(null);
        setIsRecovering(false);
        setLocked(false);
      } else {
        setSession(data.session);
      }

      if (recoveryPending !== '1' && data.session && (await isBiometricEnabled())) {
        if (mounted) setLocked(true);
      }
      if (mounted) setLoading(false);
      // Initialization complete — any SIGNED_IN after this point is a fresh login.
      initializedRef.current = true;
      // Registration confirmation still uses a deep link.
      const initialUrl = await Linking.getInitialURL();
      if (initialUrl && mounted) await handleAuthUrl(initialUrl);
    })();

    const { data: sub } = supabase.auth.onAuthStateChange((_event, next) => {
      // The cold-start routine above owns initial restoration and recovery cleanup.
      if (!initializedRef.current) return;
      // Never touch `locked` here — a fresh sign-in must enter the app directly.
      setSession(next);
      // Only a fresh login (after init) offers the enrollment prompt.
      if (_event === 'SIGNED_IN' && initializedRef.current) {
        setJustSignedIn(true);
      }
    });

    // Warm start: app already open when the user taps a confirmation link.
    const linkSub = Linking.addEventListener('url', ({ url }) => { void handleAuthUrl(url); });

    return () => {
      mounted = false;
      sub.subscription.unsubscribe();
      linkSub.remove();
    };
  }, []);

  // Sync i18n language with the user's DB preference after login / session restore.
  // The DB (users.language) takes priority over the device locale. Runs once when
  // session.user.id becomes available — a single-field, single-row query.
  useEffect(() => {
    const userId = session?.user?.id;
    if (!userId) return;

    // The venue the user was entering when they registered (user_metadata.pending_entry, written by the sign-up): adopted on the
    // first session in WHATEVER browser they confirm and sign in, then cleared. A different browser has no local pending entry.
    const metaEntry = session?.user?.user_metadata?.pending_entry;
    if (metaEntry) {
      void (async () => {
        await adoptMetadataEntry(metaEntry);
        await supabase.auth.updateUser({ data: { pending_entry: null } });
      })();
    }

    // Registration with email confirmation ON: the profile the user chose in
    // RegisterStep2 couldn't be saved without a session, so it travels in
    // user_metadata.pending_profile. Apply it on the first authenticated session,
    // then clear it. On failure (e.g. username taken meanwhile) the row keeps the
    // trigger-derived defaults and we retry next session.
    const pending = session?.user?.user_metadata?.pending_profile as
      | { username?: string; display_name?: string | null; language?: SupportedLanguage }
      | null
      | undefined;
    if (pending && typeof pending.username === 'string') {
      void (async () => {
        const { error } = await supabase
          .from('users')
          .update({
            username: pending.username,
            display_name: pending.display_name ?? null,
            language: pending.language ?? 'en',
          })
          .eq('id', userId);
        if (error) {
          console.warn('[AuthContext] pending_profile apply failed:', error.message);
          return;
        }
        if (pending.language === 'en' || pending.language === 'es') changeAppLanguage(pending.language);
        await clearLanguageChoice(); // the language chosen in the sign-up form wins
        await supabase.auth.updateUser({ data: { pending_profile: null } });
      })();
      // The pending profile carries the language — skip the DB read below so a
      // stale 'en' (trigger default) can't race and override it.
      return;
    }

    // Language picked with the ES · EN selector on the login screen: it wins over users.language
    // on the first sign-in, is saved to the account, and then the local mark is cleared.
    void (async () => {
      const choice = await getLanguageChoice();
      if (choice) {
        changeAppLanguage(choice);
        try {
          await updateMyLanguage(userId, choice);
          await clearLanguageChoice();
        } catch (err) {
          // Keep the mark so the next session retries; the screen already shows the choice.
          console.warn('[AuthContext] saving the chosen language failed:', err);
        }
        return;
      }
      const { data } = await supabase.from('users').select('language').eq('id', userId).single();
      if (data?.language && (data.language === 'en' || data.language === 'es')) {
        changeAppLanguage(data.language as SupportedLanguage);
      }
    })();
  }, [session?.user?.id]);

  const refreshAge = useCallback(async () => {
    // Read the CURRENT session (callers may hold a closure from before sign-in).
    const { data } = await supabase.auth.getSession();
    const userId = data.session?.user?.id;
    if (!userId) return;
    const confirmed = await fetchAgeConfirmed(userId);
    setAgeState({
      userId,
      status: confirmed === null ? 'error' : confirmed ? 'confirmed' : 'required',
    });
  }, []);

  // Read the 18+ confirmation whenever the signed-in user changes (email, Google,
  // Apple and pre-existing accounts all go through here).
  useEffect(() => {
    const userId = session?.user?.id;
    if (!userId) {
      setAgeState(null);
      return;
    }
    let cancelled = false;
    void fetchAgeConfirmed(userId).then((confirmed) => {
      if (cancelled) return;
      setAgeState({
        userId,
        status: confirmed === null ? 'error' : confirmed ? 'confirmed' : 'required',
      });
    });
    return () => {
      cancelled = true;
    };
  }, [session?.user?.id]);

  const holdAgeGate = useCallback((hold: boolean) => setAgeHold(hold), []);

  const unlock = useCallback(() => setLocked(false), []);
  const clearJustSignedIn = useCallback(() => setJustSignedIn(false), []);
  const beginRecovery = useCallback(async () => {
    await AsyncStorage.setItem(RECOVERY_PENDING_KEY, '1');
    setIsRecovering(true);
  }, []);
  const clearRecovery = useCallback(async () => {
    await AsyncStorage.removeItem(RECOVERY_PENDING_KEY);
    setIsRecovering(false);
  }, []);
  const signOut = useCallback(async () => {
    const userId = session?.user?.id;
    if (userId) {
      try {
        const { error } = await supabase
          .from('users')
          .update({ push_token: null })
          .eq('id', userId);
        if (error) {
          console.warn('[AuthContext] Failed to clear push token before sign out:', error.message);
        }
      } catch (error) {
        const message = error instanceof Error ? error.message : 'Unknown error';
        console.warn('[AuthContext] Failed to clear push token before sign out:', message);
      }
    }
    // Migration 299: forget the room on screen while there is still a session.
    await clearRoomView();
    setLocked(false);
    setJustSignedIn(false);
    setAgeHold(false);
    // 'local': signing out here must NOT close the session on the user's other devices.
    await supabase.auth.signOut({ scope: 'local' });
  }, [session?.user?.id]);

  const ageStatus: AgeStatus = ageHold || !session || ageState?.userId !== session.user.id
      ? 'loading'
      : ageState.status;

  const value = useMemo<AuthContextValue>(
    () => ({
      session,
      user: session?.user ?? null,
      loading,
      isAuthenticated: !!session,
      locked,
      unlock,
      justSignedIn,
      clearJustSignedIn,
      isRecovering,
      beginRecovery,
      clearRecovery,
      ageStatus,
      refreshAge,
      holdAgeGate,
      signOut,
    }),
    [ageStatus, refreshAge, holdAgeGate, session, loading, locked, unlock, justSignedIn, clearJustSignedIn, isRecovering, beginRecovery, clearRecovery, signOut],
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthContextValue {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used within an AuthProvider');
  return ctx;
}
