/**
 * JChat 3.0 — Privacy & Security Screen (Task 1.13)
 * MASTER_SPEC Section 13
 *
 * Key invariants enforced here:
 *  - Location is PERMANENTLY LOCKED off. No toggle is rendered.
 *  - Geotag defaults to OFF. Manual text only, never GPS.
 *  - No real-time location is ever exposed to other users.
 *  - All non-location settings persist to users.privacy_settings (JSONB).
 *
 * TODO(schema): add users.privacy_settings jsonb default '{}'
 */

import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  Image,
  Platform,
  Pressable,
  ScrollView,
  StatusBar,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
} from 'react-native';
import { Spinner } from '../../components/common/Spinner';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { useFocusEffect, useNavigation } from '@react-navigation/native';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';
import {
  IconChevronLeft,
  IconChevronRight,
  IconEye,
  IconEyeOff,
  IconBuildingStore,
  IconGhost,
  IconLock,
  IconTable,
  IconMapPin,
  IconMessage,
  IconPhoto,
  IconShieldLock,
  IconStar,
  IconUserCircle,
  IconUsers,
} from '@tabler/icons-react-native';

import { palette } from '../../theme/tokens';
import { useThemeColors } from '../../theme/colors';
import { useAuth } from '../../context/AuthContext';
import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { fetchVenueIdentity } from '../../services/venueNames';
import type { SettingsStackParamList } from '../../navigation/SettingsStack';
import { showAlert } from '../../utils/dialog';
import { ThemedSwitch } from '../../components/common/ThemedSwitch';
import { DEFAULT_PLACES_VISIBILITY } from '../../utils/profilePlaces';
import { galleryPrefsFrom, galleryPreview } from '../../utils/peopleGallery';
import { tableText } from '../../utils/tableLabel';
import { fetchTableVisibility, saveTableSettings } from '../../services/tableVisibility';
import { keepTableState, withTableState, type TableVisibility } from '../../utils/tableVisibility';
import { getInitials } from '../../utils/initials';

// ─────────────────────────────────────────────────────────────────────────────
// Types
// ─────────────────────────────────────────────────────────────────────────────

type VisibilityOption = 'everyone' | 'followers' | 'nobody';
type AccountVisibility = 'public' | 'private';

/**
 * Typed shape for users.privacy_settings (JSONB).
 * Stored as plain JSON in Postgres; parsed/serialized on load/save.
 *
 * TODO(schema): add users.privacy_settings jsonb default '{}'
 */
export interface PrivacySettings {
  // Profile
  accountVisibility: AccountVisibility;
  showCity: boolean;
  showActiveStatus: boolean;
  offlineMode: boolean;

  // Content
  whoSeesMyPosts: VisibilityOption;
  whoSeesPlacesTab: VisibilityOption;
  whoSeesGiftsTab: VisibilityOption;
  /** Always off by default; manual text entry only — NEVER GPS. */
  geotagEnabled: boolean;
  /** Visible profile tabs */
  tabPosts: boolean;
  tabPlaces: boolean;
  tabGifts: boolean;
  tabSaved: boolean;

  // Messages & chat
  whoCanDMMe: VisibilityOption;
  showReadReceipts: boolean;
  whoCanMentionMe: VisibilityOption;

  // In the venue (migration 291): what people in the same venue see of me in "Personas en el local".
  /** On by default (a missing key means on). Off → others see only my photo there. Never hides my chat messages. */
  showNameInVenueGallery: boolean;
  /** The older key (migration 291), used only with a server without migration 298; there users.settings.tableVisibility rules. */
  showTableInVenueGallery: boolean;
}

const DEFAULT_SETTINGS: PrivacySettings = {
  // Profile
  accountVisibility: 'public',
  showCity: true,
  showActiveStatus: true,
  offlineMode: false,

  // Content
  whoSeesMyPosts: 'everyone',
  // Safe default: only the owner sees their places until they choose otherwise (anyone who already chose keeps it).
  whoSeesPlacesTab: DEFAULT_PLACES_VISIBILITY,
  whoSeesGiftsTab: 'everyone',
  geotagEnabled: false, // OFF by default per spec
  tabPosts: true,
  tabPlaces: true,
  tabGifts: true,
  tabSaved: true,

  // Messages & chat
  whoCanDMMe: 'everyone',
  showReadReceipts: true,
  whoCanMentionMe: 'everyone',

  // In the venue
  showNameInVenueGallery: true,
  showTableInVenueGallery: false,
};

// ─────────────────────────────────────────────────────────────────────────────
// Navigation — this screen lives in SettingsStack (Privacy → BlockedUsers)
// ─────────────────────────────────────────────────────────────────────────────

type PrivacyNavProp = NativeStackNavigationProp<SettingsStackParamList, 'Privacy'>;

// ─────────────────────────────────────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────────────────────────────────────

/** Merges a partial update into the current settings and returns the full object. */
function mergeSettings(
  current: PrivacySettings,
  patch: Partial<PrivacySettings>,
): PrivacySettings {
  return { ...current, ...patch };
}

/** Parse raw JSONB value from Supabase into a typed PrivacySettings object. */
function parseSettings(raw: unknown): PrivacySettings {
  if (raw === null || raw === undefined || typeof raw !== 'object') {
    return { ...DEFAULT_SETTINGS };
  }
  const r = raw as Partial<PrivacySettings>;
  return {
    accountVisibility: r.accountVisibility ?? DEFAULT_SETTINGS.accountVisibility,
    showCity: r.showCity ?? DEFAULT_SETTINGS.showCity,
    showActiveStatus: r.showActiveStatus ?? DEFAULT_SETTINGS.showActiveStatus,
    offlineMode: r.offlineMode ?? DEFAULT_SETTINGS.offlineMode,
    whoSeesMyPosts: r.whoSeesMyPosts ?? DEFAULT_SETTINGS.whoSeesMyPosts,
    whoSeesPlacesTab: r.whoSeesPlacesTab ?? DEFAULT_SETTINGS.whoSeesPlacesTab,
    whoSeesGiftsTab: r.whoSeesGiftsTab ?? DEFAULT_SETTINGS.whoSeesGiftsTab,
    geotagEnabled: r.geotagEnabled ?? DEFAULT_SETTINGS.geotagEnabled,
    tabPosts: r.tabPosts ?? DEFAULT_SETTINGS.tabPosts,
    tabPlaces: r.tabPlaces ?? DEFAULT_SETTINGS.tabPlaces,
    tabGifts: r.tabGifts ?? DEFAULT_SETTINGS.tabGifts,
    tabSaved: r.tabSaved ?? DEFAULT_SETTINGS.tabSaved,
    whoCanDMMe: r.whoCanDMMe ?? DEFAULT_SETTINGS.whoCanDMMe,
    showReadReceipts: r.showReadReceipts ?? DEFAULT_SETTINGS.showReadReceipts,
    whoCanMentionMe: r.whoCanMentionMe ?? DEFAULT_SETTINGS.whoCanMentionMe,
    showNameInVenueGallery: galleryPrefsFrom(raw).showName,
    showTableInVenueGallery: galleryPrefsFrom(raw).showTable,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Sub-components
// ─────────────────────────────────────────────────────────────────────────────

interface SectionHeaderProps {
  title: string;
  textColor: string;
}
function SectionHeader({ title, textColor }: SectionHeaderProps) {
  return (
    <Text style={[styles.sectionHeader, { color: textColor }]}>
      {title.toUpperCase()}
    </Text>
  );
}

interface RowBaseProps {
  bgColor: string;
  borderColor: string;
  isFirst?: boolean;
  isLast?: boolean;
}

function rowBorderRadius(isFirst?: boolean, isLast?: boolean) {
  return {
    borderTopLeftRadius: isFirst ? 12 : 0,
    borderTopRightRadius: isFirst ? 12 : 0,
    borderBottomLeftRadius: isLast ? 12 : 0,
    borderBottomRightRadius: isLast ? 12 : 0,
  };
}

/** A row that renders a label on the left and a Switch on the right. */
interface ToggleRowProps extends RowBaseProps {
  testID?: string;
  icon?: React.ReactNode;
  label: string;
  subLabel?: string;
  value: boolean;
  onValueChange: (v: boolean) => void;
  labelColor: string;
  subLabelColor: string;
}
function ToggleRow({
  testID,
  icon,
  label,
  subLabel,
  value,
  onValueChange,
  bgColor,
  borderColor,
  isFirst,
  isLast,
  labelColor,
  subLabelColor,
}: ToggleRowProps) {
  return (
    <View
      style={[
        styles.row,
        { backgroundColor: bgColor, borderColor },
        rowBorderRadius(isFirst, isLast),
        !isLast && styles.rowBorderBottom,
      ]}
    >
      {icon != null && <View style={styles.rowIcon}>{icon}</View>}
      <View style={styles.rowContent}>
        <Text style={[styles.rowLabel, { color: labelColor }]}>{label}</Text>
        {subLabel != null && (
          <Text style={[styles.rowSubLabel, { color: subLabelColor }]}>
            {subLabel}
          </Text>
        )}
      </View>
      <ThemedSwitch
        testID={testID}
        value={value}
        onValueChange={onValueChange}
        trackColor={{ false: palette.textTertiary, true: palette.brand }}
        accessibilityRole="switch"
        accessibilityLabel={label}
        accessibilityState={{ checked: value }}
      />
    </View>
  );
}

/** A row that renders a label on the left and cycles through options on tap. */
interface SelectRowProps extends RowBaseProps {
  icon?: React.ReactNode;
  label: string;
  options: readonly string[];
  value: string;
  onSelect: (v: string) => void;
  labelColor: string;
  valueColor: string;
  /** Maps each option value to its localized display label. */
  displayMap: Record<string, string>;
}
function SelectRow({
  icon,
  label,
  options,
  value,
  onSelect,
  bgColor,
  borderColor,
  isFirst,
  isLast,
  labelColor,
  valueColor,
  displayMap,
}: SelectRowProps) {
  const { t } = useTranslation('settings');

  function cycleOption() {
    const idx = options.indexOf(value);
    const next = options[(idx + 1) % options.length];
    if (next !== undefined) {
      onSelect(next);
    }
  }

  const displayValue =
    displayMap[value] ??
    (value.charAt(0).toUpperCase() + value.slice(1).replace(/_/g, ' '));

  return (
    <TouchableOpacity
      onPress={cycleOption}
      activeOpacity={0.7}
      style={[
        styles.row,
        { backgroundColor: bgColor, borderColor },
        rowBorderRadius(isFirst, isLast),
        !isLast && styles.rowBorderBottom,
      ]}
      accessibilityRole="button"
      accessibilityLabel={t('privacy.selectRowA11y', { label, value: displayValue })}
    >
      {icon != null && <View style={styles.rowIcon}>{icon}</View>}
      <View style={styles.rowContent}>
        <Text style={[styles.rowLabel, { color: labelColor }]}>{label}</Text>
      </View>
      <Text style={[styles.rowValue, { color: valueColor }]}>{displayValue}</Text>
      <IconChevronRight size={16} color={valueColor} strokeWidth={2} style={styles.rowChevron} />
    </TouchableOpacity>
  );
}

/** An informational / navigation-only row (no switch, no select). */
interface InfoRowProps extends RowBaseProps {
  testID?: string;
  subLabel?: string;
  subLabelColor?: string;
  icon?: React.ReactNode;
  label: string;
  value?: string;
  onPress?: () => void;
  labelColor: string;
  valueColor: string;
  /** When true the row is not interactive — rendered as View, not TouchableOpacity. */
  locked?: boolean;
  rightBadge?: React.ReactNode;
}
function InfoRow({
  testID,
  icon,
  label,
  subLabel,
  subLabelColor,
  value,
  onPress,
  bgColor,
  borderColor,
  isFirst,
  isLast,
  labelColor,
  valueColor,
  locked = false,
  rightBadge,
}: InfoRowProps) {
  const inner = (
    <>
      {icon != null && <View style={styles.rowIcon}>{icon}</View>}
      <View style={[styles.rowContent, rightBadge != null && styles.rowContentWithBadge]}>
        <Text style={[styles.rowLabel, { color: labelColor }]}>{label}</Text>
        {subLabel != null && <Text style={[styles.rowSubLabel, { color: subLabelColor ?? valueColor }]}>{subLabel}</Text>}
      </View>
      {value != null && (
        <Text style={[styles.rowValue, { color: valueColor }]}>{value}</Text>
      )}
      {rightBadge}
      {!locked && onPress != null && (
        <IconChevronRight size={16} color={valueColor} strokeWidth={2} style={styles.rowChevron} />
      )}
    </>
  );

  const rowStyle = [
    styles.row,
    { backgroundColor: bgColor, borderColor },
    rowBorderRadius(isFirst, isLast),
    !isLast && styles.rowBorderBottom,
    rightBadge != null && styles.rowWrap,
  ];

  if (locked || onPress == null) {
    return <View testID={testID} style={rowStyle}>{inner}</View>;
  }
  return (
    <TouchableOpacity
      onPress={onPress}
      activeOpacity={0.7}
      style={rowStyle}
      accessibilityRole="button"
      accessibilityLabel={label}
    >
      {inner}
    </TouchableOpacity>
  );
}

/** "Así te ven": the card another person sees in the venue's gallery, from the two switches (no call to the server). */
function VenuePreview({
  title, preview, avatar, initials, nameHiddenText, tableText, colors,
}: {
  title: string;
  preview: { name: string | null; table: string | null };
  avatar: string | null;
  initials: string;
  nameHiddenText: string;
  tableText: (label: string) => string;
  colors: { bg: string; border: string; title: string; text: string; sub: string; avatarBg: string; initials: string };
}) {
  return (
    <View style={[previewStyles.wrap, { backgroundColor: colors.bg, borderColor: colors.border }]} accessibilityRole="summary" testID="venue-gallery-preview">
      <Text style={[previewStyles.title, { color: colors.title }]}>{title}</Text>
      <View style={previewStyles.row}>
        {avatar ? (
          <Image source={{ uri: avatar }} style={previewStyles.avatar} accessible={false} />
        ) : (
          <View style={[previewStyles.avatar, previewStyles.avatarFallback, { backgroundColor: colors.avatarBg }]}>
            <Text style={[previewStyles.initials, { color: colors.initials }]}>{initials}</Text>
          </View>
        )}
        <View style={previewStyles.texts}>
          <Text style={[previewStyles.name, { color: preview.name ? colors.text : colors.sub }]} numberOfLines={2}>
            {preview.name ?? nameHiddenText}
          </Text>
          {preview.table ? (
            <Text style={[previewStyles.table, { color: colors.sub }]} numberOfLines={2}>{tableText(preview.table)}</Text>
          ) : null}
        </View>
      </View>
    </View>
  );
}

const previewStyles = StyleSheet.create({
  wrap: { borderWidth: 1, borderRadius: 12, padding: 14, marginTop: -12, marginBottom: 24 },
  title: { fontSize: 12, fontWeight: '600', marginBottom: 10 },
  row: { flexDirection: 'row', alignItems: 'center', gap: 12 },
  avatar: { width: 56, height: 56, borderRadius: 28 },
  avatarFallback: { alignItems: 'center', justifyContent: 'center' },
  initials: { fontSize: 18, fontWeight: '700' },
  texts: { flex: 1 },
  name: { fontSize: 15, fontWeight: '600' },
  table: { fontSize: 13, marginTop: 2 },
});

// ─────────────────────────────────────────────────────────────────────────────
// Main Screen
// ─────────────────────────────────────────────────────────────────────────────

export default function PrivacyScreen() {
  const c = useThemeColors();
  const { t } = useTranslation('settings');
  const { user } = useAuth();
  const navigation = useNavigation<PrivacyNavProp>();
  const insets = useSafeAreaInsets();

  const [settings, setSettings] = useState<PrivacySettings>({ ...DEFAULT_SETTINGS });
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  // Me, only for the "así te ven" preview (public_profiles: the same name and photo the venue's gallery uses).
  const [me, setMe] = useState<{ name: string; avatar: string | null }>({ name: '', avatar: null });

  // Track the blocked users count loaded from DB.
  const [blockedCount, setBlockedCount] = useState(0);

  // Debounce timer for auto-save.
  const saveTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  // ── Blocked count — reloaded on focus so it follows unblocking ─────────────
  useFocusEffect(
    useCallback(() => {
      if (!isSupabaseConfigured || user == null) return undefined;
      let active = true;
      void supabase
        .from('blocks')
        .select('id', { count: 'exact', head: true })
        .eq('blocker_id', user.id)
        .then(({ count }) => {
          if (active) setBlockedCount(count ?? 0);
        });
      return () => {
        active = false;
      };
    }, [user]),
  );

  // ── "Show my table": the same setting as the entry sheet (users.settings, migration 298). Null = a server without it: ─
  // the switch keeps the older privacy_settings key. Reloaded on focus, since the sheet changes it too.
  const [tableState, setTableState] = useState<TableVisibility | null>(null);
  useFocusEffect(
    useCallback(() => {
      if (user == null) return undefined;
      let active = true;
      void fetchTableVisibility().then((state) => {
        if (active) setTableState((previous) => keepTableState(previous, state));
      });
      return () => {
        active = false;
      };
    }, [user]),
  );
  // Migration 301: the name is chosen at each venue, so the switch is gone. A server without it keeps the switch.
  const [venueNamesOn, setVenueNamesOn] = useState(false);
  useEffect(() => {
    if (user == null) return undefined;
    let active = true;
    // any venue id answers when the server has the feature; this one is nobody's
    void fetchVenueIdentity('00000000-0000-0000-0000-000000000000').then((identity) => {
      if (active && identity) setVenueNamesOn(true);
    });
    return () => {
      active = false;
    };
  }, [user]);

  const showTable = tableState ? tableState.visible : settings.showTableInVenueGallery;
  // Read at save time (the save of another switch is debounced and must not carry an older table value).
  const tableStateRef = useRef<TableVisibility | null>(null);
  tableStateRef.current = tableState;
  function setShowTable(value: boolean) {
    if (!tableState) {
      updateSettings({ showTableInVenueGallery: value });
      return;
    }
    const previous = tableState;
    const next: TableVisibility = { ...previous, visible: value, choice: value ? 'on' : 'off' };
    tableStateRef.current = next;
    setTableState(next);
    // The loaded copy of the old key follows the switch, so a later save cannot carry an older value.
    setSettings((current) => ({ ...current, showTableInVenueGallery: value }));
    void saveTableSettings({ tableVisibility: value ? 'on' : 'off' }).then((saved) => {
      if (saved) return;
      setTableState(previous);
      setSettings((current) => ({ ...current, showTableInVenueGallery: previous.visible }));
      showAlert(t('privacy.saveFailedTitle'), t('privacy.saveFailedMessage'));
    });
  }

  // ── Load settings on mount ─────────────────────────────────────────────────
  useEffect(() => {
    let mounted = true;
    async function load() {
      if (!isSupabaseConfigured || user == null) {
        setLoading(false);
        return;
      }
      try {
        const { data, error } = await supabase
          .from('users')
          .select('privacy_settings') // TODO(schema): add users.privacy_settings jsonb default '{}'
          .eq('id', user.id)
          .single();

        const { data: prof } = await supabase.from('public_profiles').select('display_name, username, avatar_url').eq('id', user.id).maybeSingle();
        if (mounted && prof) setMe({ name: (prof.display_name as string | null) ?? (prof.username as string | null) ?? '', avatar: (prof.avatar_url as string | null) ?? null });

        if (error) {
          // Column might not exist yet — fall back to defaults silently.
          console.warn('[PrivacyScreen] Could not load privacy_settings:', error.message);
        } else if (mounted && data != null) {
          // data is typed as any here since the column is not in the generated types yet.
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          setSettings(parseSettings((data as any).privacy_settings));
        }
      } finally {
        if (mounted) setLoading(false);
      }
    }
    void load();
    return () => {
      mounted = false;
    };
  }, [user]);

  // ── Persist settings (debounced, 800 ms after last change) ─────────────────
  const persistSettings = useCallback(
    async (next: PrivacySettings) => {
      if (!isSupabaseConfigured || user == null) return;
      setSaving(true);
      try {
        const { error } = await supabase
          .from('users')
          .update({
            // TODO(schema): add users.privacy_settings jsonb default '{}'
            privacy_settings: withTableState(next, tableStateRef.current) as unknown as Record<string, unknown>,
          } as unknown as { privacy_settings: Record<string, unknown> })
          .eq('id', user.id);
        if (error) {
          console.warn('[PrivacyScreen] Could not save privacy_settings:', error.message);
          showAlert(t('privacy.saveFailedTitle'), t('privacy.saveFailedMessage'));
        }
      } finally {
        setSaving(false);
      }
    },
    [user, t],
  );

  function updateSettings(patch: Partial<PrivacySettings>) {
    setSettings((prev) => {
      const next = mergeSettings(prev, patch);
      // Debounce the Supabase write.
      if (saveTimer.current != null) clearTimeout(saveTimer.current);
      saveTimer.current = setTimeout(() => {
        void persistSettings(next);
      }, 800);
      return next;
    });
  }

  // Cleanup timer on unmount.
  useEffect(() => {
    return () => {
      if (saveTimer.current != null) clearTimeout(saveTimer.current);
    };
  }, []);

  // ── Navigate to BlockedUsers ───────────────────────────────────────────────
  function handleManageBlocked() {
    navigation.navigate('BlockedUsers');
  }

  // ── Shared row colors ──────────────────────────────────────────────────────
  const rowBg = c.bgSurface;
  const rowBorder = c.borderSubtle;
  const labelColor = c.textPrimary;
  const subLabelColor = c.textSecondary;
  const valueColor = c.textSecondary;
  const iconColor = c.textSecondary;

  const VISIBILITY_OPTIONS: readonly VisibilityOption[] = ['everyone', 'followers', 'nobody'];
  const ACCOUNT_VIS_OPTIONS: readonly AccountVisibility[] = ['public', 'private'];

  // Localized display labels for the cycling SelectRows.
  const VIS_LABELS: Record<string, string> = {
    everyone: t('privacy.visEveryone'),
    followers: t('privacy.visFollowers'),
    nobody: t('privacy.visNobody'),
  };
  // The places row reads "Only me" (the other visibility rows keep "Nobody": for messages it means no one can write).
  const PLACES_LABELS: Record<string, string> = {
    everyone: t('privacy.visEveryone'),
    followers: t('privacy.visFollowers'),
    nobody: t('privacy.visOnlyMe'),
  };
  const ACC_LABELS: Record<string, string> = {
    public: t('privacy.accPublic'),
    private: t('privacy.accPrivate'),
  };

  // ── Render ─────────────────────────────────────────────────────────────────
  if (loading) {
    return (
      <View style={[styles.centered, { backgroundColor: c.bgBase }]}>
        <Spinner color={palette.brand} />
      </View>
    );
  }

  return (
    <View style={[styles.screen, { backgroundColor: c.bgBase }]}>
      <StatusBar barStyle={c.bgBase === palette.bgBase ? 'light-content' : 'dark-content'} />

      {/* ── Header ──────────────────────────────────────────────────────────── */}
      <View
        style={[
          styles.header,
          { paddingTop: insets.top + 12, backgroundColor: c.bgBase, borderBottomColor: c.borderSubtle },
        ]}
      >
        <Pressable
          testID="back-button"
          onPress={() => navigation.goBack()}
          style={styles.backButton}
          accessibilityRole="button"
          accessibilityLabel={t('back', { ns: 'common' })}
        >
          <IconChevronLeft size={24} color={c.brandText} strokeWidth={2} />
        </Pressable>
        <Text style={[styles.headerTitle, { color: c.textPrimary }]}>
          {t('main.privacySettings')}
        </Text>
      </View>

      <ScrollView
        style={{ flex: 1 }}
        contentContainerStyle={styles.scrollContent}
        showsVerticalScrollIndicator={false}
      >
      {/* ── LOCATION WARNING BANNER (always pinned at top) ─────────────────── */}
      {/* PRIVACY: location is permanently locked — never render a toggle here */}
      <View
        style={[
          styles.locationBanner,
          {
            backgroundColor: `${palette.danger}18`, // danger at ~10% opacity
            borderColor: `${palette.danger}55`,
          },
        ]}
        accessibilityRole="text"
        accessibilityLabel={t('privacy.bannerA11y')}
      >
        <IconShieldLock size={20} color={palette.danger} strokeWidth={2} />
        <Text style={[styles.locationBannerText, { color: c.dangerText }]}>
          {t('privacy.bannerText')}
        </Text>
      </View>

      {saving && (
        <View style={styles.savingRow}>
          <Spinner size="small" color={palette.brand} />
          <Text style={[styles.savingText, { color: c.textTertiary }]}>{t('privacy.saving')}</Text>
        </View>
      )}

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION 1 — Profile
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionProfile')} textColor={c.textTertiary} />
      <View style={styles.card}>
        {/* Account visibility: Public / Private */}
        <SelectRow
          icon={<IconUserCircle size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.accountVisibility')}
          options={ACCOUNT_VIS_OPTIONS}
          value={settings.accountVisibility}
          onSelect={(v) =>
            updateSettings({ accountVisibility: v as AccountVisibility })
          }
          displayMap={ACC_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          isFirst
          labelColor={labelColor}
          valueColor={valueColor}
        />

        {/* City of residence: Show / Hide (manual text — never GPS) */}
        <ToggleRow
          icon={<IconMapPin size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.cityOfResidence')}
          subLabel={t('privacy.cityOfResidenceSub')}
          value={settings.showCity}
          onValueChange={(v) => updateSettings({ showCity: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Active status: Show / Hide */}
        <ToggleRow
          icon={<IconEye size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.activeStatus')}
          subLabel={t('privacy.activeStatusSub')}
          value={settings.showActiveStatus}
          onValueChange={(v) => updateSettings({ showActiveStatus: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Offline mode toggle */}
        <ToggleRow
          icon={<IconGhost size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.offlineMode')}
          subLabel={t('privacy.offlineModeSub')}
          value={settings.offlineMode}
          onValueChange={(v) => updateSettings({ offlineMode: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          isLast
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />
      </View>

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION 2 — Content
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionContent')} textColor={c.textTertiary} />
      <View style={styles.card}>
        {/* Who sees my posts */}
        <SelectRow
          icon={<IconPhoto size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.whoSeesPosts')}
          options={VISIBILITY_OPTIONS}
          value={settings.whoSeesMyPosts}
          onSelect={(v) => updateSettings({ whoSeesMyPosts: v as VisibilityOption })}
          displayMap={VIS_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          isFirst
          labelColor={labelColor}
          valueColor={valueColor}
        />

        {/* Places visited tab (NO timestamps ever) */}
        <SelectRow
          icon={<IconMapPin size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.placesVisitedTab')}
          options={VISIBILITY_OPTIONS}
          value={settings.whoSeesPlacesTab}
          onSelect={(v) => updateSettings({ whoSeesPlacesTab: v as VisibilityOption })}
          displayMap={PLACES_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          valueColor={valueColor}
        />

        {/* Gifts received tab */}
        <SelectRow
          icon={<IconStar size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.giftsReceivedTab')}
          options={VISIBILITY_OPTIONS}
          value={settings.whoSeesGiftsTab}
          onSelect={(v) => updateSettings({ whoSeesGiftsTab: v as VisibilityOption })}
          displayMap={VIS_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          valueColor={valueColor}
        />

        {/* Geotag on posts — OFF by default, manual text only, NEVER GPS */}
        <ToggleRow
          icon={<IconMapPin size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.geotag')}
          subLabel={t('privacy.geotagSub')}
          value={settings.geotagEnabled}
          onValueChange={(v) => updateSettings({ geotagEnabled: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Visible profile tabs — Posts */}
        <ToggleRow
          testID="setting-tabPosts"
          label={t('privacy.showPostsTab')}
          value={settings.tabPosts}
          onValueChange={(v) => updateSettings({ tabPosts: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Visible profile tabs — Places */}
        <ToggleRow
          testID="setting-tabPlaces"
          label={t('privacy.showPlacesTab')}
          value={settings.tabPlaces}
          onValueChange={(v) => updateSettings({ tabPlaces: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Visible profile tabs — Gifts */}
        <ToggleRow
          testID="setting-tabGifts"
          label={t('privacy.showGiftsTab')}
          value={settings.tabGifts}
          onValueChange={(v) => updateSettings({ tabGifts: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Visible profile tabs — Saved */}
        <ToggleRow
          testID="setting-tabSaved"
          label={t('privacy.showSavedTab')}
          value={settings.tabSaved}
          onValueChange={(v) => updateSettings({ tabSaved: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          isLast
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />
      </View>

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION 3 — Messages & Chat
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionMessages')} textColor={c.textTertiary} />
      <View style={styles.card}>
        {/* Who can DM me */}
        <SelectRow
          icon={<IconMessage size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.whoCanDM')}
          options={VISIBILITY_OPTIONS}
          value={settings.whoCanDMMe}
          onSelect={(v) => updateSettings({ whoCanDMMe: v as VisibilityOption })}
          displayMap={VIS_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          isFirst
          labelColor={labelColor}
          valueColor={valueColor}
        />

        {/* Read receipts */}
        <ToggleRow
          icon={<IconEyeOff size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.readReceipts')}
          subLabel={t('privacy.readReceiptsSub')}
          value={settings.showReadReceipts}
          onValueChange={(v) => updateSettings({ showReadReceipts: v })}
          bgColor={rowBg}
          borderColor={rowBorder}
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />

        {/* Who can mention me */}
        <SelectRow
          icon={<IconUsers size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.whoCanMention')}
          options={VISIBILITY_OPTIONS}
          value={settings.whoCanMentionMe}
          onSelect={(v) => updateSettings({ whoCanMentionMe: v as VisibilityOption })}
          displayMap={VIS_LABELS}
          bgColor={rowBg}
          borderColor={rowBorder}
          isLast
          labelColor={labelColor}
          valueColor={valueColor}
        />
      </View>

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION — In the venue (migration 291): what others see of me in "Personas en el local"
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionVenue')} textColor={c.textTertiary} />
      <View style={styles.card}>
        {venueNamesOn ? (
          <InfoRow
            testID="setting-venue-name-info"
            icon={<IconBuildingStore size={20} color={iconColor} strokeWidth={1.5} />}
            label={t('privacy.venueNameInfo')}
            subLabel={t('privacy.venueNameInfoSub')}
            bgColor={rowBg}
            borderColor={rowBorder}
            isFirst
            labelColor={labelColor}
            subLabelColor={subLabelColor}
            valueColor={valueColor}
          />
        ) : (
          <ToggleRow
            testID="setting-showNameInVenueGallery"
            icon={<IconBuildingStore size={20} color={iconColor} strokeWidth={1.5} />}
            label={t('privacy.venueShowName')}
            subLabel={t('privacy.venueShowNameSub')}
            value={settings.showNameInVenueGallery}
            onValueChange={(v) => updateSettings({ showNameInVenueGallery: v })}
            bgColor={rowBg}
            borderColor={rowBorder}
            isFirst
            labelColor={labelColor}
            subLabelColor={subLabelColor}
          />
        )}
        <ToggleRow
          testID="setting-showTableInVenueGallery"
          icon={<IconTable size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.venueShowTable')}
          subLabel={t('privacy.venueShowTableSub')}
          value={showTable}
          onValueChange={setShowTable}
          bgColor={rowBg}
          borderColor={rowBorder}
          isLast
          labelColor={labelColor}
          subLabelColor={subLabelColor}
        />
      </View>
      <VenuePreview
        title={t('privacy.venuePreviewTitle')}
        preview={galleryPreview(
          { showName: settings.showNameInVenueGallery, showTable },
          { displayName: me.name, tableLabel: t('privacy.venuePreviewTable') },
        )}
        avatar={me.avatar}
        initials={getInitials(me.name || '?')}
        nameHiddenText={t('privacy.venuePreviewNoName')}
        tableText={(label) => tableText(label, (n) => t('privacy.venuePreviewTableLine', { label: n }))}
        colors={{ bg: rowBg, border: rowBorder, title: c.textTertiary, text: c.textPrimary, sub: c.textSecondary, avatarBg: c.bgElevated, initials: c.textSecondary }}
      />

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION 4 — Location (LOCKED)
          PRIVACY: location is permanently locked — never render a toggle here
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionLocation')} textColor={c.textTertiary} />
      <View style={styles.card}>
        {/* PRIVACY: location is permanently locked — never render a toggle here */}
        <InfoRow
          icon={
            // Icon in danger (red) as per spec
            <IconShieldLock size={20} color={palette.danger} strokeWidth={1.5} />
          }
          label={t('privacy.realtimeLocation')}
          bgColor={rowBg}
          borderColor={rowBorder}
          isFirst
          isLast
          locked // NO interactive control — permanently locked off
          labelColor={labelColor}
          valueColor={palette.danger}
          rightBadge={
            <View
              style={[
                styles.lockedBadge,
                { backgroundColor: `${palette.danger}18`, borderColor: `${palette.danger}44` },
              ]}
            >
              <IconLock size={11} color={palette.danger} strokeWidth={2.5} />
              <Text style={[styles.lockedBadgeText, { color: c.dangerText }]}>
                {t('privacy.alwaysOffLocked')}
              </Text>
            </View>
          }
        />
      </View>

      {/* ══════════════════════════════════════════════════════════════════════
          SECTION 5 — Blocked Users
         ══════════════════════════════════════════════════════════════════════ */}
      <SectionHeader title={t('privacy.sectionBlocked')} textColor={c.textTertiary} />
      <View style={styles.card}>
        <InfoRow
          icon={<IconUsers size={20} color={iconColor} strokeWidth={1.5} />}
          label={t('privacy.blockedUsers')}
          value={blockedCount > 0 ? String(blockedCount) : t('privacy.none')}
          onPress={handleManageBlocked}
          bgColor={rowBg}
          borderColor={rowBorder}
          isFirst
          isLast
          labelColor={labelColor}
          valueColor={valueColor}
        />
      </View>

      {/* Bottom spacer */}
      <View style={styles.bottomSpacer} />
      </ScrollView>
    </View>
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Styles
// ─────────────────────────────────────────────────────────────────────────────

const styles = StyleSheet.create({
  screen: { flex: 1 },

  header: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingBottom: 12,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  backButton: { marginRight: 8, padding: 4 },
  headerTitle: {
    flex: 1,
    fontSize: 18,
    fontWeight: '600',
  },

  scrollContent: {
    paddingHorizontal: 16,
    paddingTop: 16,
    paddingBottom: 40,
  },

  centered: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },

  // ── Location warning banner ────────────────────────────────────────────────
  locationBanner: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    paddingVertical: 12,
    paddingHorizontal: 14,
    borderRadius: 12,
    borderWidth: 1,
    marginBottom: 24,
  },
  locationBannerText: {
    flex: 1,
    fontSize: 13,
    fontWeight: '500',
    lineHeight: 18,
  },

  // ── Saving indicator ──────────────────────────────────────────────────────
  savingRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6,
    marginBottom: 8,
    justifyContent: 'flex-end',
  },
  savingText: {
    fontSize: 12,
    fontWeight: '400',
  },

  // ── Section header ─────────────────────────────────────────────────────────
  sectionHeader: {
    fontSize: 12,
    fontWeight: '600',
    letterSpacing: 0.5,
    marginBottom: 8,
    marginTop: 4,
    paddingHorizontal: 4,
  },

  // ── Card container ─────────────────────────────────────────────────────────
  card: {
    borderRadius: 12,
    overflow: 'hidden',
    marginBottom: 24,
  },

  // ── Row base ───────────────────────────────────────────────────────────────
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    minHeight: 52,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderWidth: 1,
    // Border-bottom-only between rows; top/bottom radii via rowBorderRadius().
    borderTopWidth: 0,
    borderLeftWidth: 0,
    borderRightWidth: 0,
  },
  rowBorderBottom: {
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  rowIcon: {
    marginRight: 12,
    opacity: 0.8,
  },
  rowContent: {
    flex: 1,
    paddingRight: 8,
  },
  // A row with a badge (the locked Location row): the label keeps a readable width and the badge wraps below it on
  // narrow phones, instead of squeezing the label to ~60 px and breaking words mid-word.
  rowContentWithBadge: {
    minWidth: 150,
  },
  rowWrap: {
    flexWrap: 'wrap',
    rowGap: 6,
  },
  rowLabel: {
    fontSize: 15,
    fontWeight: '400',
  },
  rowSubLabel: {
    fontSize: 12,
    fontWeight: '400',
    marginTop: 2,
    lineHeight: 16,
  },
  rowValue: {
    fontSize: 14,
    fontWeight: '400',
    marginRight: 2,
  },
  rowChevron: {
    marginLeft: 2,
  },

  // ── Locked badge ───────────────────────────────────────────────────────────
  lockedBadge: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 4,
    paddingHorizontal: 8,
    paddingVertical: 4,
    borderRadius: 20,
    borderWidth: 1,
    marginLeft: 4,
    flexShrink: 0, // the badge keeps its width; the label wraps by words instead of being squeezed mid-word on narrow phones
  },
  lockedBadgeText: {
    fontSize: 11,
    fontWeight: '600',
    letterSpacing: 0.1,
  },

  // ── Bottom spacer ──────────────────────────────────────────────────────────
  bottomSpacer: {
    height: 16,
  },
});
