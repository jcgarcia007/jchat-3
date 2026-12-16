/**
 * JChat 3.0 — ChatRoomScreen (Task 2.4)
 *
 * Central XL chat room screen.
 *
 * ── Flow ──────────────────────────────────────────────────────────────────────
 * 1. Load room + business + sub-rooms.
 * 2. Show IncognitoToggle gate (bottom sheet) before user enters.
 * 3. After entering, apply theme from room.chat_theme_id.
 * 4. Subscribe to Realtime messages on mount; unsubscribe on unmount.
 * 5. Infinite scroll upward for older messages (page 50 at a time).
 * 6. Sub-room tabs — selecting a protected one shows PasswordEntrySheet.
 * 7. ChatInput sends text or photo; expands AttachmentPanel.
 * 8. Long-press a user avatar → UserActionSheet.
 * 9. MapReactionButton in the input area (the check-in button is not shown in this version).
 *
 * ── Slot markers ──────────────────────────────────────────────────────────────
 * // TODO(Task 2.5): PinnedBanner — sticky between sub-room tabs and message list.
 * // TODO(Task 2.5): PinMessageSheet — long-press message options.
 * // TODO(Task 2.6): OfferCard in MessageBubble (type === 'offer').
 * // TODO(Task 2.6): CreateOfferSheet — from AttachmentPanel Offer button.
 */

import React, {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  AppState,
  FlatList,
  KeyboardAvoidingView,
  Linking,
  NativeScrollEvent,
  NativeSyntheticEvent,
  Platform,
  Pressable,
  ScrollView,
  useWindowDimensions,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { Spinner } from '../../components/common/Spinner';
import { AppModal } from '../../components/common/AppModal';
import { BusinessIcon } from '../../components/common/BusinessIcon';
import { IconMapPin } from '@tabler/icons-react-native';
import { useTranslation } from 'react-i18next';
import { SafeAreaView, useSafeAreaInsets } from 'react-native-safe-area-context';
import { useFocusEffect, useIsFocused, useNavigation, useRoute } from '@react-navigation/native';
import type { RouteProp } from '@react-navigation/native';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';

import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { useGeofenceGate, formatDistanceM } from './useGeofenceGate';
import { getForegroundPermissionInfo } from '../../services/geofence';
import { locationGateView } from '../../utils/locationGate';
import { getChatPermissions, EMPTY_PERMISSIONS, getBusinessRoleMap } from '../../services/permissions';
import type { ChatPermissions, ChatRole } from '../../services/permissions';
import { uploadImage } from '../../services/storage';
import { EntryLegalLine, LanguageSelector, MatchEntryNotice } from '../../components/match/MatchEntryNotice';
import { MatchQrScanner } from '../../components/match/MatchQrScanner';
import { joinMatchVenue, joinMatchWithQr } from '../../services/matchPresence';
import { fetchVenueAccess } from '../../services/venueAccess';
import { goBackOrHome } from '../../utils/navFlow';
import { createEnabledChecker, type EnabledChecker } from '../../utils/todEnabledChecker';
import { confirmLeaveVenue } from '../../utils/confirmLeaveVenue';
import { setWebThemeColorOverride } from '../../utils/webThemeColor';
import { useVenueSession } from '../../context/VenueSessionContext';
import { cancelClosesSheetOnly, finePrintPinned, sheetGap, sheetOnMount, sheetOnNonce, type EntrySheet } from '../../utils/entrySheet';
import { ChatNotificationsSheet } from '../../components/chat/ChatNotificationsSheet';
import { ChatMoreSheet } from '../../components/chat/ChatMoreSheet';
import { OwnProfileMenu } from '../../components/chat/OwnProfileMenu';
import { ProfileMenuHint } from '../../components/chat/ProfileMenuHint';
import { useProfileMenuHint } from '../../hooks/useProfileMenuHint';
import { profileHintAllowed } from '../../utils/profileHint';
import { changeMyAvatar } from '../../services/avatar';
import { subscribeMyProfileChanged } from '../../services/profileEvents';
import { fetchVenueProfiles, subscribeVenueNameChanged } from '../../services/venueNames';
import { useVenueIdentity } from '../../hooks/useVenueIdentity';
import { rowName, staleNames } from '../../utils/venueNames';
import { VenueNameRow } from '../../components/chat/VenueNameRow';
import { VenueNameSheet } from '../../components/chat/VenueNameSheet';
import { GiftSheet } from '../../components/gift/GiftSheet';
import { useGiftAvailable } from '../../hooks/useGiftAvailable';
import { useRoomPresence } from '../../hooks/useRoomPresence';
import { useRoomViewBeat } from '../../hooks/useRoomViewBeat';
import { useTableVisibility } from '../../hooks/useTableVisibility';
import { needsTableNotice } from '../../utils/tableVisibility';
import { TableNoticeSheet } from '../../components/chat/TableNoticeSheet';
import { withOwnerSelf } from '../../utils/roomPresence';
import { useOrdersBar } from '../../context/OrdersBarContext';
import { useNotifications } from '../../hooks/useNotifications';
import { useDmUnread } from '../../hooks/useDmUnread';
import { useResilientChannel } from '../../hooks/useResilientChannel';
import { useVisualViewportInset } from '../../hooks/useVisualViewportInset';
import { publicMenuUrl, venueMenuTarget } from '../../utils/venueMenuTarget';
import { subscribeMenuOrderClaimed, subscribeMenuOrderSent } from '../../services/menuEvents';
import { InlineToast } from '../../components/common/InlineToast';
import { ReconnectingBanner } from '../../components/common/ReconnectingBanner';
import { InlineRetryRow } from '../../components/common/InlineRetryRow';
import { mergeMessages, planResync } from '../../utils/mergeMessages';
import { createProfileCache, settleOptimistic, type ProfileCache } from '../../utils/messageProfiles';
import { retryWithTimeout } from '../../utils/retryWithTimeout';
import type { NotificationRoute } from '../../services/notifications';
import { openNotificationRoute, useNotificationPresenter } from '../../hooks/useNotificationPresenter';
import { useMatchPresence } from '../../hooks/useMatchPresence';
import {
  fetchGames,
  hasSeenMatchNotice,
  isMatchEnabledForBusiness,
  markMatchNoticeSeen,
  matchLeaveVenue,
} from '../../services/match';
import type { GameRow } from '../../services/match';
import { loadUserSettings, updateMySettings } from '../../services/userSettings';
import { useAuth } from '../../context/AuthContext';
import { getChatTheme } from '../../theme/chatThemes';
import { useThemeColors } from '../../theme/colors';

import { ChatTopBar } from '../../components/chat/ChatTopBar';
import { PeopleGalleryPanel } from '../../components/chat/PeopleGalleryPanel';
import { claimMyTable, retryMyTableNow } from '../../services/tableSeat';
import { confirmEntryTable, proposedTableFor, type ProposedTable } from '../../services/venueTable';
import { galleryBottomOffset, nextGalleryOpen } from '../../utils/peopleGallery';
import { useKeyboardOpen } from '../../hooks/useKeyboardOpen';
import type { BusinessSummary, UserSummary } from '../../components/chat/ChatTopBar';
import { SubRoomTabs } from '../../components/chat/SubRoomTabs';
import type { SubRoom } from '../../components/chat/SubRoomTabs';
import { ChatInput } from '../../components/chat/ChatInput';
import { OpenInAppBanner } from '../../components/web/OpenInAppBanner';
import { useInviteMoment } from '../../hooks/useInviteMoment';
import { claimInviteMoment } from '../../services/inviteState';
import type { VoiceRecording } from '../../components/common/VoiceRecorderBar';
import { discardLocalRecording, uploadRoomVoice } from '../../services/voiceNotes';
import { limitMessage, toUserMessage } from '../../utils/errors';
import { MessageBubble } from '../../components/chat/MessageBubble';
import type { ChatMessage, UserAnchor } from '../../components/chat/MessageBubble';
import UserQuickCard from '../../components/chat/UserQuickCard';
import { quickCardIdentity } from '../../utils/quickCardAvatar';
import { ImageViewerModal } from '../../components/ImageViewerModal';
import { IncognitoToggle, INCOGNITO_ENABLED, isIncognitoValid } from '../../components/chat/IncognitoToggle';
import type { IncognitoState } from '../../components/chat/IncognitoToggle';
import { PasswordEntrySheet } from '../../components/chat/PasswordEntrySheet';
import { PinnedBanner } from '../../components/chat/PinnedBanner';
import { PinMessageSheet } from '../../components/chat/PinMessageSheet';
import { CreateOfferSheet } from '../../components/chat/CreateOfferSheet';
import { ServiceCallSheet } from '../../components/chat/ServiceCallSheet';
import { UserActionSheet } from '../../components/chat/UserActionSheet';
import type { ViewerRole } from '../../components/chat/UserActionSheet';
import { usePresenceChannels } from './usePresenceChannels';
import { getOrCreateConversation, DmGateError } from '../../services/dms';
import { blockUser, getBlockRelations } from '../../services/blocks';
import { ReportReasonSheet } from '../../components/report/ReportReasonSheet';
import { MessageActionSheet } from '../../components/chat/MessageActionSheet';
import { TodChatProvider } from '../../components/games/TodChatProvider';
import { TodRoundsBar } from '../../components/games/TodRoundsBar';
import { isTodEnabledForBusiness, isTodMessageType } from '../../services/tod';

import type { MainStackParamList } from '../../navigation/AppNavigator';
import { resetToMapTab } from '../../navigation/navigationRef';
import { palette } from '../../theme/tokens';
import { confirm, showAlert } from '../../utils/dialog';

// ── Types ──────────────────────────────────────────────────────────────────────

type ChatRoomRoute = RouteProp<MainStackParamList, 'ChatRoom'>;
type ChatRoomNav = NativeStackNavigationProp<MainStackParamList, 'ChatRoom'>;

interface RoomData {
  id: string;
  business_id: string;
  parent_room_id: string | null;
  name: string;
  chat_theme_id: number;
  is_main: boolean;
  is_password_protected: boolean;
  sort: number;
  description: string | null;
}

// ── Demo data (rendered when Supabase is not configured) ───────────────────────

const DEMO_BUSINESS: BusinessSummary = {
  id: 'demo-biz',
  name: 'The Rooftop Bar',
  icon_emoji: '🍸',
  menu_enabled: true,
};

const DEMO_ROOMS: SubRoom[] = [
  { id: 'demo-main', name: 'Main', is_main: true, is_password_protected: false, sort: 0, chat_theme_id: 1 },
  { id: 'demo-vip', name: 'VIP Lounge', is_main: false, is_password_protected: true, sort: 1, chat_theme_id: 4 },
  { id: 'demo-bar', name: 'Bar', is_main: false, is_password_protected: false, sort: 2, chat_theme_id: 1 },
];

const DEMO_USERS: UserSummary[] = [
  { id: 'u1', display_name: 'Alex', avatar_url: null },
  { id: 'u2', display_name: 'Jordan', avatar_url: null },
  { id: 'u3', display_name: 'River', avatar_url: null },
];

const DEMO_MESSAGES: ChatMessage[] = [
  {
    id: 'dm1',
    room_id: 'demo-main',
    user_id: 'u1',
    body: 'Welcome to The Rooftop Bar! 🎉',
    type: 'system',
    media_url: null,
    metadata: {},
    is_system: true,
    created_at: new Date(Date.now() - 3 * 60 * 1000).toISOString(),
    sender_name: 'System',
  },
  {
    id: 'dm2',
    room_id: 'demo-main',
    user_id: 'u1',
    body: 'Hey everyone! The rooftop is open tonight 🌟',
    type: 'text',
    media_url: null,
    metadata: {},
    is_system: false,
    created_at: new Date(Date.now() - 2 * 60 * 1000).toISOString(),
    sender_name: 'Alex',
  },
  {
    id: 'dm3',
    room_id: 'demo-main',
    user_id: 'u2',
    body: "Amazing view up here! Can't wait for the sunset",
    type: 'text',
    media_url: null,
    metadata: {},
    is_system: false,
    created_at: new Date(Date.now() - 90 * 1000).toISOString(),
    sender_name: 'Jordan',
  },
  {
    id: 'dm4',
    room_id: 'demo-main',
    user_id: 'u3',
    body: 'Is the kitchen still open?',
    type: 'text',
    media_url: null,
    metadata: {},
    is_system: false,
    created_at: new Date(Date.now() - 30 * 1000).toISOString(),
    sender_name: 'River',
  },
];

// ── Page size for infinite scroll ─────────────────────────────────────────────

const PAGE_SIZE = 50;
/** Same columns for the page load and the catch-up after a Realtime gap. */
const MESSAGE_COLUMNS = 'id, room_id, user_id, body, type, media_url, metadata, is_system, created_at';
/** Most messages fetched when catching up after a Realtime gap. */
const RESYNC_LIMIT = 50;
/** Catch-up request: 3 attempts, each a new request that times out by itself (services/fetchWithTimeout). */
const RESYNC_REQUEST = { attempts: 3, delayMs: 1_500 } as const;
/** After a catch-up failed (all attempts timed out): try again every 15 s, at most 8 times. */
const RESYNC_LATER_MS = 15_000;
const RESYNC_LATER_MAX = 8;
const AUTOSCROLL_BOTTOM_THRESHOLD = 80;

/** An incognito message shows its nickname, never my real name / photo. */
const isIncognitoMessage = (message: ChatMessage): boolean => message.metadata?.incognito === true;

// ── Component ──────────────────────────────────────────────────────────────────

export default function ChatRoomScreen() {
  const route = useRoute<ChatRoomRoute>();
  const navigation = useNavigation<ChatRoomNav>();
  const { user } = useAuth();
  const themeColors = useThemeColors();
  const { t, i18n } = useTranslation('chat');
  const { t: tc } = useTranslation('common');
  const { t: tPos } = useTranslation('pos');

  const matchLanguage: 'en' | 'es' = i18n.language?.startsWith('es') ? 'es' : 'en';
  // Entry sheet language: starts in the app's language, changes ONLY the sheet's texts (never i18n.language).
  const [sheetLang, setSheetLang] = useState<'en' | 'es'>(matchLanguage);
  const gt = useMemo(() => i18n.getFixedT(sheetLang, 'chat'), [i18n, sheetLang]);
  const gtMatch = useMemo(() => i18n.getFixedT(sheetLang, 'match'), [i18n, sheetLang]);

  const rootRoomId = route.params.id;

  // ── State ──────────────────────────────────────────────────────────────────

  // The system text size and window height decide where the sheet's fine print goes, and re-lay it out when they change.
  const { height: windowHeight, fontScale } = useWindowDimensions();

  // Pre-entry incognito gate
  // The entry sheet comes up every time the venue is entered from outside the chat, not on the way back to it (utils/entrySheet.ts).
  const venue = useVenueSession();
  const entryNonce = route.params.entryNonce;
  const [sheet, setSheet] = useState<EntrySheet>(() => sheetOnMount({ sessionRoomId: venue.session?.roomId, roomId: rootRoomId, entryNonce }));
  /** Not inside yet: no presence, no heartbeat. With the session open the sheet is only on top and these keep running. */
  const entryVisible = sheet === 'first';
  const sheetOpen = sheet !== 'closed';
  /** Goes up with each outside entry: the values shown in the sheet are asked again. */
  const [entryRevision, setEntryRevision] = useState(0);
  /** The table a link proposed for this sheet: claimed on Enter, forgotten on Cancel (and it dies with the screen). */
  const proposedTableRef = useRef<ProposedTable | null>(null);
  // The nonce counts once: it is taken out of the route as soon as it is read.
  useEffect(() => {
    if (!entryNonce) return;
    proposedTableRef.current = proposedTableFor(entryNonce, rootRoomId);
    navigation.setParams({ entryNonce: undefined });
    setSheet((current) => sheetOnNonce(current, entryNonce));
    setEntryRevision((value) => value + 1);
  }, [entryNonce, navigation, rootRoomId]);
  // The entry/gate sheet is a native Modal: it floats above any screen pushed on top (e.g. the pick-up menu on iOS).
  const screenFocused = useIsFocused();
  const [incognitoState, setIncognitoState] = useState<IncognitoState>({ enabled: false, nickname: '' });
  const [incognitoError, setIncognitoError] = useState<string | undefined>(undefined);
  /** Locked after entering — cannot change mid-session. */
  const [enteredIncognito, setEnteredIncognito] = useState<IncognitoState | null>(null);

  // Room data
  const [room, setRoom] = useState<RoomData | null>(null);
  const [business, setBusiness] = useState<BusinessSummary | null>(null);
  // Kept separate from BusinessSummary (shared with ChatTopBar) — only the
  // geofence gate needs it, to detect the owner (épica geocerca Fase 3.2).
  const [businessOwnerId, setBusinessOwnerId] = useState<string | null>(null);
  // Kept separate — used to construct the WebView URL and routing.
  const [businessSlug, setBusinessSlug] = useState<string | null>(null);
  const [menuMode, setMenuMode] = useState<string | null>(null);
  const [externalMenuUrl, setExternalMenuUrl] = useState<string | null>(null);
  const [subRooms, setSubRooms] = useState<SubRoom[]>([]);
  // loadMessages staleness guards: latest request id and the room currently on screen.
  const loadSeqRef = useRef(0);
  const activeRoomIdRef = useRef(rootRoomId);
  const [activeRoomId, setActiveRoomId] = useState<string>(rootRoomId);
  activeRoomIdRef.current = activeRoomId;

  // Sub-room password
  const [pendingProtectedRoom, setPendingProtectedRoom] = useState<SubRoom | null>(null);
  const [passwordSheetVisible, setPasswordSheetVisible] = useState(false);
  const [unlockedRoomIds, setUnlockedRoomIds] = useState<Set<string>>(new Set());

  // Messages
  const [messages, setMessages] = useState<ChatMessage[]>([]);
  // Latest list, for the catch-up after a Realtime gap (newest-first).
  const resyncRetryRef = useRef<{ timer: ReturnType<typeof setTimeout> | null; failures: number }>({ timer: null, failures: 0 });
  const messagesRef = useRef<ChatMessage[]>([]);
  messagesRef.current = messages;
  const [loadingMessages, setLoadingMessages] = useState(false);
  // A page of messages could not be loaded: `before` is the page that failed (undefined = the newest page).
  const [loadError, setLoadError] = useState<{ before?: string } | null>(null);
  const [hasMore, setHasMore] = useState(true);
  const oldestTimestampRef = useRef<string | null>(null);
  // Cache user_id → display name to resolve sender_name for realtime messages
  // One profile cache for the room (utils/messageProfiles): members, earlier messages and my own profile are applied
  // at once; a missing author is fetched ONCE (shared in-flight request) and the message is patched when it arrives.
  // Its two Maps are the name / avatar caches the rest of the screen reads.
  const profileCacheRef = useRef<ProfileCache | null>(null);
  // Names are the venue's (migration 301). Without the venue id yet, fail: the cache asks again, it never guesses a name.
  const venueIdRef = useRef<string | null>(null);
  venueIdRef.current = room?.business_id ?? null;
  if (!profileCacheRef.current) {
    profileCacheRef.current = createProfileCache((ids) =>
      venueIdRef.current ? fetchVenueProfiles(venueIdRef.current, ids) : Promise.reject(new Error('venue not loaded')));
  }
  const profileCache = profileCacheRef.current;
  const userNameCacheRef = useRef(profileCache.names);
  // Cache user_id → avatar_url (null = no avatar) to resolve sender_avatar
  const userAvatarCacheRef = useRef(profileCache.avatars);
  // Fills in the author's profile on a message that was added without it (Realtime, optimistic): one shared lookup,
  // one more try a few seconds later if it failed. Messages that are already gone are left alone.
  const patchSenderRef = useRef<(messageId: string, userId: string | null | undefined) => void>(() => undefined);
  patchSenderRef.current = (messageId, userId) => {
    if (!userId || profileCache.known(userId)) return;
    const attempt = (retry: boolean) => {
      void profileCache.ensure([userId]).then(() => {
        if (profileCache.known(userId)) {
          setMessages((prev) => prev.map((m) => (m.id === messageId && !isIncognitoMessage(m) ? profileCache.apply(m, { incognito: false }) : m)));
        } else if (retry) {
          setTimeout(() => attempt(false), 3000);
        }
      });
    };
    attempt(true);
  };
  const flatListRef = useRef<FlatList>(null);
  // Fullscreen photo viewer: the tapped image's URL (null = closed).
  const [viewerImage, setViewerImage] = useState<string | null>(null);
  // With the inverted list, "near bottom" means scroll offset near 0 (newest).
  const isNearBottomRef = useRef(true);

  // Bumped when I change my name / photo: the people list is asked again.
  const [selfRevision, setSelfRevision] = useState(0);

  // Users related to me by a block (either direction): their messages and presence are hidden.
  const [blockedIds, setBlockedIds] = useState<Set<string>>(new Set());

  // Users optimistically hidden after remove/ban (presence sync catches up).
  const [hiddenUserIds, setHiddenUserIds] = useState<Set<string>>(new Set());

  // UserActionSheet
  const [userSheet, setUserSheet] = useState<{
    visible: boolean;
    userId: string;
    userName: string;
  }>({ visible: false, userId: '', userName: '' });

  // UserQuickCard (tap on avatar/name → anchored popover)
  const [quickCard, setQuickCard] = useState<{
    visible: boolean;
    userId: string;
    userName: string;
    /** The photo the room's avatar row shows for this person (presence payload), or undefined → the initial. */
    avatarUrl?: string;
    anchor: UserAnchor;
  }>({ visible: false, userId: '', userName: '', anchor: { x: 0, y: 0, width: 0, height: 0 } });

  // Loading state
  const [initialLoading, setInitialLoading] = useState(true);

  // ── Theme (follows the active sub-room) ─────────────────────────────────────

  const activeSubRoomData = subRooms.find((r) => r.id === activeRoomId) ?? null;
  const chatTheme = getChatTheme(activeSubRoomData?.chat_theme_id ?? room?.chat_theme_id ?? 1);
  // Web: the browser bar (iOS status bar) takes the chat top bar colour while the chat is open.
  useEffect(() => {
    setWebThemeColorOverride(chatTheme.topBg);
    return () => setWebThemeColorOverride(null);
  }, [chatTheme.topBg]);

  // ── Who is here ─────────────────────────────────────────────────────────────
  // The list comes from the server (entry room: the one with geo-presence). The public presence channels carry no
  // identities and only tell us that something changed.

  const anchorRoomId = rootRoomId;
  const mainRoomId = subRooms.find((r) => r.is_main)?.id;

  // The list of the room on screen; in a table's subchat the server splits it in two groups (migration 299).
  const { people, signal: presenceChanged } = useRoomPresence({
    roomId: activeRoomId,
    anchorRoomId: rootRoomId,
    enabled: isSupabaseConfigured && !entryVisible && !!user?.id,
    fallbackName: t('chatRoom.fallbackUserName'),
    refreshKey: `${blockedIds.size}:${hiddenUserIds.size}:${selfRevision}`,
  });

  const [, setNamesVersion] = useState(0);
  useEffect(() => {
    if (!people.length || !venueIdRef.current) return;
    const ids = staleNames(people, (id) => profileCache.names.get(id), profileCache.known);
    if (!ids.length) return;
    void profileCache.reload(ids).then((changed) => {
      if (changed.length) setMessages((prev) => prev.map((m) => (changed.includes(m.user_id) && !isIncognitoMessage(m) ? profileCache.apply(m, { incognito: false }) : m)));
      setNamesVersion((value) => value + 1); // the "@handle" of the owner / staff comes from the cache
    });
  }, [people, profileCache]);

  // Which room I am looking at, while the chat is on screen.
  useRoomViewBeat(isSupabaseConfigured && !sheetOpen && screenFocused && !!user?.id ? activeRoomId : null);

  usePresenceChannels({
    mainRoomId,
    anchorRoomId,
    signedIn: !!user?.id,
    entryVisible,
    onChange: presenceChanged,
  });

  // ── Geofence gate (regla de oro — épica geocerca Fase 3.2) ─────────────────
  // UX only: the real barrier is server-side (check_geofence_and_join_room +
  // can_access_room, Fase 3.1). Gated on the entry room (rootRoomId) — a
  // known limitation is that switching to a sub-room with a different
  // room_id is not separately geo-gated by this hook (flagged, not fixed
  // here per spec scope; see the session report).
  const isOwner = !!user?.id && !!businessOwnerId && user.id === businessOwnerId;

  const handleExpelled = useCallback(() => {
    // Web only: a second line about the app, once per session (claimInviteMoment is false on devices / with the switch off).
    const inviteLine = claimInviteMoment('exitedArea') ? `\n\n${t('chatRoom.geoRemovedInvite')}` : '';
    showAlert(t('chatRoom.errorTitle'), `${t('chatRoom.geoRemoved', { business: business?.name ?? '' })}${inviteLine}`);
    venue.endSession('expelled'); // a CONFIRMED exit (the user was told above): the server hides / purges the venue's ephemeral content
    resetToMapTab(business?.name); // always the Map, whatever is open over the room (a DM, a profile, the menu, the games…)
  }, [t, business, venue]);

  // A table scanned before the entry was confirmed is saved now (and once more a moment later, when the geofence reading has landed).
  useEffect(() => {
    if (sheetOpen || isOwner) return undefined;
    retryMyTableNow();
    const timer = setTimeout(retryMyTableNow, 4000);
    return () => clearTimeout(timer);
  }, [sheetOpen, isOwner]);

  // ── People gallery ("Personas en el local"): a panel over the chat, same list as the row of photos ──
  const [galleryOpen, setGalleryOpen] = useState(false);
  const [topBarBottom, setTopBarBottom] = useState(0);
  const [containerHeight, setContainerHeight] = useState(0);
  const [composerTop, setComposerTop] = useState(0);
  const containerRef = useRef<View>(null);
  const composerRef = useRef<View>(null);
  // Position of the message bar inside the chat container, measured on screen (onLayout is not refired on web when only the y changes).
  const measureComposer = useCallback(() => {
    const root = containerRef.current;
    const bar = composerRef.current;
    if (!root || !bar || typeof root.measureInWindow !== 'function') return;
    root.measureInWindow((_rx, ry, _rw, rh) => {
      bar.measureInWindow((_bx, by) => { setContainerHeight(rh); setComposerTop(by - ry); });
    });
  }, []); // y of the message bar inside the chat container
  const galleryKeyboardOpen = useKeyboardOpen();
  const galleryComposerHeight = galleryBottomOffset(containerHeight, composerTop);
  const toggleGallery = useCallback(() => {
    measureComposer();
    setGalleryOpen((open) => nextGalleryOpen(open, 'toggle', galleryKeyboardOpen));
  }, [galleryKeyboardOpen, measureComposer]);
  const closeGallery = useCallback(() => setGalleryOpen((open) => nextGalleryOpen(open, 'close')), []);
  // Changing room or opening the keyboard closes it (the row of photos steps aside with the keyboard too).
  useEffect(() => { setGalleryOpen((open) => nextGalleryOpen(open, 'room-changed')); }, [activeRoomId]);
  useEffect(() => { if (galleryKeyboardOpen) setGalleryOpen((open) => nextGalleryOpen(open, 'keyboard-opened')); }, [galleryKeyboardOpen]);
  const gateInsets = useSafeAreaInsets(); // the entry sheet clears the system navigation bar (3-button bar)
  const geoGate = useGeofenceGate({
    roomId: rootRoomId,
    isOwner,
    entered: !entryVisible,
    geometry: venue.geometry,
    onExpelled: handleExpelled,
  });

  // ── Match (Fase D1): availability, entry-notice state and presence heartbeat ──────────────
  const matchBusinessId = room?.business_id ?? null;

  // Table context from a table QR when the chat is REOPENED for a venue whose session already exists
  // (a first entry passes it to startSession instead).
  const enteredTableLabel = route.params.tableLabel;
  // "Show my table" (migration 298): the row of the entry sheet, or the one-time sheet for someone already inside.
  // With the session open the sheet also offers the switch for the table I am already at.
  const sessionTable = sheetOpen && venue.session?.businessId === matchBusinessId ? venue.session?.tableLabel : undefined;
  const sheetTableLabel = enteredTableLabel ?? sessionTable;
  const tableVisibility = useTableVisibility({ businessId: matchBusinessId, userId: user?.id, tableLabel: sheetTableLabel, revision: entryRevision });
  const tableChoice = sheetTableLabel && tableVisibility.state && tableVisibility.staff === false
    ? { label: sheetTableLabel, on: tableVisibility.on, onChange: tableVisibility.setOn }
    : null;
  const showTableNotice = screenFocused && !tableVisibility.closed && needsTableNotice({
    tableLabel: enteredTableLabel, entered: !sheetOpen, state: tableVisibility.state, staff: tableVisibility.staff,
  });
  const { acknowledge: acknowledgeTable, hiding: hidingTable, dismiss: dismissTableNotice } = tableVisibility;
  const tableSaveFailed = useCallback(() => showAlert(t('chatRoom.errorTitle'), t('tableVisibility.hideFailed')), [t]);
  const sessionBusinessId = venue.session?.businessId ?? null;
  const setSessionTableLabel = venue.setTableLabel;
  useEffect(() => {
    // Not while the sheet is up: cancelling it must leave the open session as it was.
    if (!sheetOpen && enteredTableLabel && sessionBusinessId && sessionBusinessId === matchBusinessId) {
      setSessionTableLabel(enteredTableLabel);
    }
  }, [sheetOpen, enteredTableLabel, sessionBusinessId, matchBusinessId, setSessionTableLabel]);
  const [matchAvailable, setMatchAvailable] = useState(false);
  const [matchGames, setMatchGames] = useState<GameRow[]>([]);
  const [gamesEnabled, setGamesEnabled] = useState(true);
  const [matchNoticeFull, setMatchNoticeFull] = useState(true);
  // Truth or Dare is enabled per venue by the owner (off by default); independent from Match.
  const [todAvailable, setTodAvailable] = useState(false);

  useEffect(() => {
    if (!isSupabaseConfigured || !matchBusinessId || !user?.id) return;
    let alive = true;
    void Promise.all([
      isMatchEnabledForBusiness(matchBusinessId),
      fetchGames(),
      loadUserSettings(user.id),
      hasSeenMatchNotice(matchBusinessId),
    ])
      .then(([available, games, settings, seen]) => {
        if (!alive) return;
        setMatchAvailable(available);
        setMatchGames(games);
        setGamesEnabled(settings.gamesEnabled ?? true);
        setMatchNoticeFull(!seen);
      })
      .catch(() => {
        if (alive) {
          setMatchAvailable(false); // fail closed: no Match UI if we can't confirm
        }
      });
    return () => {
      alive = false;
    };
  }, [matchBusinessId, user?.id, entryRevision]);

  // Truth or Dare has its OWN check, apart from the calls above (a failure of Match, the games list or the settings can no longer switch it off). It is
  // asked when the chat opens, whenever this screen regains focus and when the app returns to the foreground: the owner can switch the game on while
  // someone is already in the venue. One request at a time; an answer after leaving the screen or changing venue is dropped (utils/todEnabledChecker.ts).
  // The service answers false when it cannot confirm, so no game UI appears unless the server said yes.
  const todCheckerRef = useRef<EnabledChecker | null>(null);
  useEffect(() => {
    if (!isSupabaseConfigured || !matchBusinessId || !user?.id) return undefined;
    const checker = createEnabledChecker(isTodEnabledForBusiness, setTodAvailable);
    todCheckerRef.current = checker;
    void checker.refresh(matchBusinessId);
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') void checker.refresh(matchBusinessId);
    });
    return () => {
      subscription.remove();
      checker.dispose();
      todCheckerRef.current = null;
    };
  }, [matchBusinessId, user?.id]);
  useFocusEffect(
    useCallback(() => {
      void todCheckerRef.current?.refresh(matchBusinessId);
    }, [matchBusinessId]),
  );

  const handleGamesEnabledChange = useCallback((value: boolean) => {
    setGamesEnabled(value);
    updateMySettings({ gamesEnabled: value }).catch(() => setGamesEnabled(!value));
  }, []);

  // The owner has no geofence reading (the gate skips them), so they don't join Match.
  // ONE switch (users.settings.gamesEnabled) governs every game: Match is on when the venue has it and the person takes part in games.
  const matchActive = matchAvailable && gamesEnabled;
  useMatchPresence({
    businessId: matchBusinessId,
    roomId: rootRoomId,
    enabled: !entryVisible && matchActive && !isOwner,
    reading: geoGate.lastCoords,
  });

  // The venue session owns the heartbeat while the chat is minimized; tell it when the chat is open.
  const sessionRoomId = venue.session?.roomId ?? null;
  const { setChatMounted, setMatchActive } = venue;
  useEffect(() => {
    if (sheetOpen || sessionRoomId !== rootRoomId) return;
    setChatMounted(true);
    return () => setChatMounted(false);
  }, [sheetOpen, sessionRoomId, rootRoomId, setChatMounted]);
  useEffect(() => {
    if (!sheetOpen && sessionRoomId === rootRoomId) setMatchActive(matchActive);
  }, [sheetOpen, matchActive, sessionRoomId, rootRoomId, setMatchActive]);

  // Games panel / ⋯ menu / QR (Fase D1). Hidden for the owner (no geofence reading → not in Match).
  const [qrScannerVisible, setQrScannerVisible] = useState(false);
  // Truth or Dare needs no check-in or Match opt-in: only the owner's switch and the user's own "play games" setting.
  const todActive = todAvailable && gamesEnabled;
  const gamesAvailable = (matchActive || todActive) && !isOwner;
  const panelGames = useMemo(
    () =>
      matchGames
        .filter((g) => (g.key === 'match' && matchActive) || (g.key === 'truth_or_dare' && todActive))
        .map((g) => ({ key: g.key, name: matchLanguage === 'es' ? g.name_es : g.name_en })),
    [matchGames, matchLanguage, matchActive, todActive],
  );

  const handleGamePress = useCallback(
    (key: string) => {
      if (!matchBusinessId) return;
      if (key === 'match') {
        // The explicit entry to Match (migration 256): the ONLY place besides the venue QR that enrols the person. The heartbeat never does.
        // joinMatchVenue sets the presence to 'checking' synchronously, so Match opens on "verifying" and not on "idle".
        void joinMatchVenue(matchBusinessId, rootRoomId);
        navigation.navigate('MatchHome', { businessId: matchBusinessId, businessName: business?.name });
      } else if (key === 'truth_or_dare') {
        // The card is published in the room the player is looking at right now.
        navigation.navigate('TodHome', { businessId: matchBusinessId, businessName: business?.name, roomId: activeRoomId });
      }
    },
    [navigation, matchBusinessId, rootRoomId, business?.name, activeRoomId],
  );

  const handleQrToken = useCallback((token: string) => {
    setQrScannerVisible(false);
    void joinMatchWithQr(token); // the QR is an explicit entry to Match
  }, []);

  // 🔔 notifications sheet + ⋯ options sheet (replace the old native Alert).
  const [bellOpen, setBellOpen] = useState(false);
  // 🎁 Gift (from the quick card / user sheet): only offered while both are present at the venue.
  const [giftTarget, setGiftTarget] = useState<{ id: string; name: string } | null>(null);
  const [moreOpen, setMoreOpen] = useState(false);
  const [nameSheetOpen, setNameSheetOpen] = useState(false);
  /** Set when the in-chat name sheet continues the entry (nickname clash): it keeps the language picked on the entry sheet. */
  const [clashSheetLang, setClashSheetLang] = useState<'en' | 'es' | null>(null);
  const [ownMenuOpen, setOwnMenuOpen] = useState(false);
  // First-time hint pointing at ⋯ ("Tu perfil está aquí"): inside the chat only, never over the entry screen.
  const moreButtonRef = useRef<View>(null);
  const profileHint = useProfileMenuHint({ userId: user?.id, enabled: profileHintAllowed({ entryVisible: sheetOpen, inChat: true }) && !initialLoading });
  const {
    notifications: allNotifications,
    unreadCount,
    markRead: markNotificationRead,
    markAllRead: markAllNotificationsRead,
    undoMarkAll: undoMarkAllNotifications,
    refresh: refreshNotifications,
  } = useNotifications({ passive: true });
  // Red dot on the 💬 button of the top bar (shared source with the Messages tab dot).
  const { hasUnread: hasUnreadDms } = useDmUnread();
  const { pinnedOrders } = useOrdersBar();
  const { visible: visibleNotifications, textFor: notificationTextFor } = useNotificationPresenter(allNotifications);

  const quickGift = useGiftAvailable(quickCard.visible ? quickCard.userId : null);
  const sheetGift = useGiftAvailable(userSheet.visible ? userSheet.userId : null);

  const handleOpenNotificationRoute = useCallback(
    (route: NotificationRoute) => {
      // M2: a staff notice for THIS venue's chat has nowhere to go (already here); ChatRoom cannot switch rooms without remounting
      if (route.screen === 'ChatRoom' && route.params.id === rootRoomId) return;
      openNotificationRoute(navigation as unknown as { navigate: (screen: string, params?: unknown) => void }, route);
    },
    [navigation, rootRoomId],
  );

  // "Salir del local" is the only way (besides leaving the area) to end the venue session.
  const handleLeaveVenue = useCallback(() => {
    void confirmLeaveVenue(business?.name ?? '', isOwner).then((accepted) => {
      if (!accepted) return;
      // Ends the session and lands on the Map whatever is open over the chat (web: the root says "Saliste de {local}").
      void venue.leaveVenue().then(() => resetToMapTab(business?.name));
    });
  }, [business?.name, venue, isOwner]);

  // The people in the venue's chat; demo mode falls back to demo users. A block or a removal hides the person at once.
  // The owner has no geo-presence: they are added to their own row, with the name / photo this screen already holds.
  const peopleWithOwner = withOwnerSelf(
    people,
    {
      id: user?.id,
      display_name: (user?.id ? userNameCacheRef.current.get(user.id) : undefined) ?? t('chatRoom.fallbackUserName'),
      avatar_url: (user?.id ? userAvatarCacheRef.current.get(user.id) : undefined) ?? null,
    },
    { isOwner, incognito: !!enteredIncognito?.enabled },
  );
  const usersInRoom = (isSupabaseConfigured ? peopleWithOwner : DEMO_USERS).filter(
    (u) => !hiddenUserIds.has(u.id) && !blockedIds.has(u.id),
  ).map((u) => (u.id !== user?.id && profileCache.handles.has(u.id) ? { ...u, handle: profileCache.handles.get(u.id) } : u));
  const activeCount = usersInRoom.length;
  // The quick card reads the same presence list as the avatar row (see utils/quickCardAvatar.ts).
  const usersInRoomRef = useRef(usersInRoom);
  usersInRoomRef.current = usersInRoom;

  // ── Block relations: loaded when entering the room and every time we come back ──
  const refreshBlocks = useCallback(async () => {
    if (!isSupabaseConfigured) return;
    try {
      setBlockedIds(await getBlockRelations());
    } catch (err) {
      console.warn('[ChatRoom] block relations error:', err);
    }
  }, []);

  // ── Bans are enforced by the server; here the banned user is told and sent out ──
  const notifyBanned = useCallback(() => {
    showAlert(t('chatRoom.bannedTitle'), t('chatRoom.bannedMessage'));
  }, [t]);

  const checkBannedFromRoom = useCallback(
    async (roomId: string): Promise<boolean> => {
      if (!isSupabaseConfigured || !user?.id || isOwner) return false;
      try {
        const { data } = await supabase.rpc('is_banned_from_room', { p_room: roomId, p_user: user.id });
        return data === true;
      } catch {
        return false; // can't tell: the server still refuses what a ban forbids
      }
    },
    [user?.id, isOwner],
  );

  // On entering the room and on every return to it: refresh blocks and re-check the ban.
  useFocusEffect(
    useCallback(() => {
      if (entryVisible) return;
      void refreshBlocks();
      void checkBannedFromRoom(rootRoomId).then((banned) => {
        if (!banned) return;
        notifyBanned();
        navigation.goBack();
      });
    }, [entryVisible, refreshBlocks, checkBannedFromRoom, rootRoomId, notifyBanned, navigation]),
  );

  // Messages from blocked users never render: initial load, pagination and realtime all
  // go through this one filter.
  const visibleMessages = useMemo(
    () => (blockedIds.size === 0 ? messages : messages.filter((m) => !blockedIds.has(m.user_id))),
    [messages, blockedIds],
  );

  // ── Hide native header (we render our own ChatTopBar) ─────────────────────

  useLayoutEffect(() => {
    navigation.setOptions({ headerShown: false });
  }, [navigation]);

  // ── Load room + business ───────────────────────────────────────────────────

  useEffect(() => {
    if (!isSupabaseConfigured) {
      // Demo mode
      setRoom({
        id: rootRoomId,
        business_id: DEMO_BUSINESS.id,
        parent_room_id: null,
        name: 'Main',
        chat_theme_id: 1,
        is_main: true,
        is_password_protected: false,
        sort: 0,
        description: null,
      });
      setBusiness(DEMO_BUSINESS);
      setSubRooms(DEMO_ROOMS);
      // Inverted list: newest first (demo data is oldest→newest, so reverse once).
      setMessages([...DEMO_MESSAGES].reverse());
      setInitialLoading(false);
      return;
    }

    void (async () => {
      try {
        // Load the room (could be a sub-room)
        const { data: roomData, error: roomErr } = await supabase
          .from('rooms')
          .select('id, business_id, parent_room_id, name, chat_theme_id, is_main, is_password_protected, sort, description')
          .eq('id', rootRoomId)
          .single();

        if (roomErr || !roomData) {
          showAlert(t('chatRoom.errorTitle'), t('chatRoom.roomNotFound'));
          navigation.goBack();
          return;
        }

        const typedRoom = roomData as RoomData;
        setRoom(typedRoom);
        setActiveRoomId(typedRoom.id);

        // Load business
        const { data: bizData } = await supabase
          .from('businesses')
          .select('id, name, icon_emoji, icon_url, menu_enabled, owner_id, slug, menu_mode, external_menu_url')
          .eq('id', typedRoom.business_id)
          .single();

        if (bizData) {
          setBusiness(bizData as BusinessSummary);
          setBusinessOwnerId((bizData as { owner_id: string | null }).owner_id ?? null);
          setBusinessSlug((bizData as { slug: string | null }).slug ?? null);
          setMenuMode((bizData as { menu_mode: string | null }).menu_mode ?? null);
          setExternalMenuUrl((bizData as { external_menu_url: string | null }).external_menu_url ?? null);
        }

        // Load all the business's rooms (main + sub-rooms). RLS allows any
        // authenticated user to read rooms. Aligned with web (DISENO_SUBCHATS §1).
        const { data: subData } = await supabase
          .from('rooms')
          .select('id, name, is_main, is_password_protected, sort, chat_theme_id')
          .eq('business_id', typedRoom.business_id)
          .eq('is_active', true)
          .order('sort', { ascending: true });

        if (subData) {
          // is_main first, then by sort.
          const list = (subData as SubRoom[]).slice().sort((a, b) =>
            a.is_main !== b.is_main ? (a.is_main ? -1 : 1) : a.sort - b.sort,
          );
          setSubRooms(list);
        }

        setInitialLoading(false);
      } catch (err) {
        console.error('ChatRoomScreen load error:', err);
        setInitialLoading(false);
      }
    })();
  }, [rootRoomId, navigation, t]);

  // ── Load messages (initial page) ───────────────────────────────────────────

  /**
   * Turns raw `messages` rows into ChatMessages: resolves sender names (the venue's) and avatars and fills the caches. Shared by the page load and the catch-up.
   */
  const hydrateRows = useCallback(async (rows: Record<string, unknown>[]): Promise<ChatMessage[]> => {
    // A failed profile lookup must not lose the messages: they show with the generic sender name (and the next
    // message from that author retries the lookup).
    await profileCache.ensure(rows.map((r) => r.user_id as string | null));
    return rows.map((row) => {
      const message = row as unknown as ChatMessage;
      return profileCache.apply(message, { incognito: isIncognitoMessage(message) });
    });
  }, [profileCache]);

  const loadMessages = useCallback(async (roomId: string, before?: string) => {
    if (!isSupabaseConfigured) return;
    // A newer load, or a switch to another room, makes this response stale: drop it.
    const requestId = ++loadSeqRef.current;
    const isStale = () => requestId !== loadSeqRef.current || roomId !== activeRoomIdRef.current;
    setLoadingMessages(true);
    try {
      let query = supabase
        .from('messages')
        .select(MESSAGE_COLUMNS)
        .eq('room_id', roomId)
        .order('created_at', { ascending: false })
        .limit(PAGE_SIZE);

      if (before) {
        query = query.lt('created_at', before);
      }

      const { data, error } = await query;
      if (isStale()) return;
      if (error) throw error;
      const rows = data ?? [];

      const msgs = await hydrateRows(rows as unknown as Record<string, unknown>[]);
      if (isStale()) return;
      setLoadError(null);
      setHasMore(msgs.length === PAGE_SIZE);
      if (msgs.length > 0) {
        // msgs is DESC (newest→oldest); the last element is the oldest of the page.
        oldestTimestampRef.current = msgs[msgs.length - 1]?.created_at ?? null;
      }

      // Inverted list keeps messages in DESC order (index 0 = newest = bottom).
      if (before) {
        // Older page → append at the END (older side, visually the top).
        setMessages((prev) => [...prev, ...msgs]);
      } else {
        setMessages(msgs);
      }
    } catch (err) {
      // Network / server failure: say so (with Retry) instead of leaving an empty chat with no explanation.
      console.error('loadMessages error:', err);
      if (!isStale()) setLoadError({ before });
    } finally {
      if (requestId === loadSeqRef.current) setLoadingMessages(false);
    }
  }, [hydrateRows]);

  /**
   * Catch-up after the live channel was down (resubscribed, app back to the foreground, network back): the LAST page
   * of the room from the server (same table / columns / filters as the first page, no created_at filter — it never
   * depends on the device clock). If it overlaps the list (a known id) it is merged without duplicates; if it does
   * not (more new messages than a page, or an empty list) the first page is reloaded so there is no hole. The request
   * has a timeout and retries: right after a network change it can hang on a dead connection. Silent on failure: the
   * next trigger tries again. (A message hidden while the channel was down is not removed here — the hide arrives as
   * an UPDATE event, which a gap loses.)
   */
  const resyncMessages = useCallback(async (roomId: string) => {
    if (!isSupabaseConfigured) return;
    if (resyncRetryRef.current.timer) clearTimeout(resyncRetryRef.current.timer);
    resyncRetryRef.current.timer = null;
    try {
      const { data, error } = await retryWithTimeout(
        () =>
          supabase
            .from('messages')
            .select(MESSAGE_COLUMNS)
            .eq('room_id', roomId)
            .order('created_at', { ascending: false })
            .limit(RESYNC_LIMIT),
        RESYNC_REQUEST,
      );
      if (error || !data || roomId !== activeRoomIdRef.current) return;
      const rows = data as unknown as Record<string, unknown>[];
      if (planResync(messagesRef.current, rows as unknown as { id: string; created_at: string }[]) === 'reload') {
        void loadMessages(roomId);
        return;
      }
      // Hydrate only what is not on screen yet (names / avatars of new senders).
      const onScreen = new Set(messagesRef.current.map((row) => row.id));
      const missed = await hydrateRows(rows.filter((row) => !onScreen.has(String(row.id))));
      if (roomId !== activeRoomIdRef.current) return;
      setMessages((prev) => mergeMessages(prev, missed));
      resyncRetryRef.current.failures = 0;
    } catch (err) {
      console.warn('[ChatRoom] resync error', err);
      // The network may still be settling (requests can stall for a while after it comes back): try again later.
      const retry = resyncRetryRef.current;
      if (retry.failures < RESYNC_LATER_MAX && roomId === activeRoomIdRef.current) {
        retry.failures += 1;
        retry.timer = setTimeout(() => {
          retry.timer = null;
          if (roomId === activeRoomIdRef.current) void resyncMessages(roomId);
        }, RESYNC_LATER_MS);
      }
    }
  }, [loadMessages, hydrateRows]);

  // A pending "try again later" must not outlive the screen.
  useEffect(() => () => {
    if (resyncRetryRef.current.timer) clearTimeout(resyncRetryRef.current.timer);
  }, []);

  useEffect(() => {
    if (initialLoading || entryVisible) return;
    void loadMessages(activeRoomId);
  }, [activeRoomId, initialLoading, entryVisible, loadMessages]);

  // Coming back to the venue within the hour gave back a pending exit (venue_session_resume): read the history again.
  // Skipped on mount (the effect above already loads it) and while the chat is not showing yet.
  const historyEpochRef = useRef(venue.historyEpoch);
  useEffect(() => {
    if (historyEpochRef.current === venue.historyEpoch) return;
    historyEpochRef.current = venue.historyEpoch;
    if (initialLoading || entryVisible) return;
    void loadMessages(activeRoomId);
  }, [venue.historyEpoch, initialLoading, entryVisible, activeRoomId, loadMessages]);

  // My own name at this venue (and photo) in the cache: the optimistic message and my bubbles use it.
  const refreshMyName = useCallback(async () => {
    const userId = user?.id;
    if (!isSupabaseConfigured || !userId || !venueIdRef.current) return;
    await profileCache.reload([userId]);
    // Messages of mine painted before this arrived are patched with my photo / name.
    setMessages((prev) => prev.map((m) => (m.user_id === userId && !isIncognitoMessage(m) ? profileCache.apply(m, { incognito: false }) : m)));
    setSelfRevision((value) => value + 1);
  }, [user?.id, profileCache]);

  useEffect(() => {
    void refreshMyName();
  }, [refreshMyName, room?.business_id]);

  const { identity: venueIdentity, reload: reloadVenueIdentity } = useVenueIdentity(room?.business_id);
  const venueIdentityRef = useRef(venueIdentity);
  venueIdentityRef.current = venueIdentity;
  useEffect(() => subscribeVenueNameChanged((changed) => { if (changed === venueIdRef.current) void refreshMyName(); }), [refreshMyName]);

  // Inside the venue: if somebody present already had my nickname, ask for another (once per visit).
  const clashAskedRef = useRef(false);
  const sheetLangRef = useRef(sheetLang);
  sheetLangRef.current = sheetLang;
  useEffect(() => {
    if (sheetOpen) return;
    void reloadVenueIdentity().then((identity) => {
      if (!identity) return;
      void refreshMyName();
      if (identity.clash && !clashAskedRef.current) { clashAskedRef.current = true; setClashSheetLang(sheetLangRef.current); setNameSheetOpen(true); }
    });
  }, [sheetOpen, reloadVenueIdentity, refreshMyName]);
  // The sheet came up again: the name it shows is asked again.
  useEffect(() => {
    if (entryRevision) void reloadVenueIdentity();
  }, [entryRevision, reloadVenueIdentity]);

  // My public name, only for the "My name" option of the sheet.
  const [profileName, setProfileName] = useState<string | null>(null);
  useEffect(() => {
    if (!isSupabaseConfigured || !user?.id) return undefined;
    let cancelled = false;
    void supabase.from('public_profiles').select('display_name').eq('id', user.id).maybeSingle()
      .then(({ data }) => { if (!cancelled) setProfileName((data?.display_name as string | null | undefined) ?? null); });
    return () => { cancelled = true; };
  }, [user?.id]);

  // ── Realtime subscription (messages) ──────────────────────────────────────
  const meId = user?.id;

  // The channel recovers by itself (backoff + catch-up); "Reconectando…" shows if it stays down > 3 s.
  const { reconnecting: channelReconnecting } = useResilientChannel({
    enabled: isSupabaseConfigured && !entryVisible,
    name: `room-messages:${activeRoomId}`,
    scopeKey: `${activeRoomId}:${meId ?? ''}`,
    configure: (channel) =>
      channel
        .on(
          'postgres_changes',
          {
            event: 'INSERT',
            schema: 'public',
            table: 'messages',
            filter: `room_id=eq.${activeRoomId}`,
          },
          (payload) => {
            const raw = payload.new as ChatMessage;
            // The Realtime row is the bare `messages` row: the author's profile comes from the cache (members,
            // earlier messages, my own profile) and, if it is not there, from ONE shared lookup that patches the
            // message when it arrives — never left on the fallback initial.
            const newMsg = profileCache.apply(raw, { incognito: isIncognitoMessage(raw) });
            setMessages((prev) => {
              // Avoid duplicates. Inverted list → prepend (index 0 = newest = bottom).
              if (prev.some((m) => m.id === newMsg.id)) return prev;
              return [newMsg, ...prev];
            });
            // With the inverted list a new message at index 0 appears at the bottom
            // automatically: if the user is at the bottom they see it; if they
            // scrolled up to read history, they are not yanked down.
            // An incognito sender is never given the real profile (nickname, no photo): nothing to look up.
            if (!isIncognitoMessage(raw)) patchSenderRef.current(raw.id, raw.user_id);
          },
        )
        .on(
          'postgres_changes',
          {
            event: 'UPDATE',
            schema: 'public',
            table: 'messages',
            filter: `room_id=eq.${activeRoomId}`,
          },
          (payload) => {
            // A moderator hid the message (migration 213): everyone but its author drops it from the list at once.
            const row = payload.new as {
              id?: string;
              user_id?: string;
              type?: string;
              metadata?: Record<string, unknown>;
              hidden_at?: string | null;
            };
            if (row.hidden_at && row.id && row.user_id !== meId) {
              setMessages((prev) => prev.filter((m) => m.id !== row.id));
            } else if (row.id && isTodMessageType(row.type) && row.metadata) {
              // Truth or Dare: the server patches plays / status / applause in the message metadata.
              const metadata = row.metadata;
              setMessages((prev) => prev.map((m) => (m.id === row.id ? { ...m, metadata } : m)));
            }
          },
        ),
    onResubscribed: () => {
      void resyncMessages(activeRoomIdRef.current);
    },
  });

  // Web only (0 on iOS / Android): how much of the page the on-screen keyboard covers, to lift the input.
  const webKeyboardInset = useVisualViewportInset();

  // Presence (main + anchor + visited) is owned by usePresenceChannels above.

  // ── Handlers ───────────────────────────────────────────────────────────────

  /**
   * Called when the user confirms entry (after incognito selection). For
   * non-owners this now also runs the geofence gate (permission → GPS →
   * RPC) before revealing the chat — the owner skips it entirely (Paso 1).
   */
  const handleEnter = useCallback(async () => {
    // Business (incl. owner_id) hasn't loaded yet — bail rather than risk a
    // false-negative owner check racing the fetch. Button is disabled below
    // while initialLoading anyway; this is the belt-and-suspenders guard.
    if (initialLoading) return;
    if (INCOGNITO_ENABLED && !isIncognitoValid(incognitoState)) {
      setIncognitoError(t('chatRoom.nicknameRequired'));
      return;
    }
    setIncognitoError(undefined);
    // Switching the table off is saved BEFORE becoming present (and entry stops if it cannot be saved).
    if (hidingTable && !(await acknowledgeTable())) {
      tableSaveFailed();
      return;
    }
    const granted = await geoGate.checkAndEnter();
    if (!granted) return; // stays on the entry gate; geoGate.gateStatus drives the message shown
    // Saved before the person shows up as present: "I saw the notice", and the switch if they touched it.
    if (!hidingTable) await acknowledgeTable();
    // Incognito is hidden (INCOGNITO_ENABLED): any stored choice counts as off.
    setEnteredIncognito(INCOGNITO_ENABLED ? incognitoState : null);
    if (matchBusinessId && (matchAvailable || todAvailable)) {
      void markMatchNoticeSeen(matchBusinessId);
      // Switching "Take part in games" off at the entry notice = leaving the venue's Match (same RPC; idempotent).
      if (matchAvailable && !gamesEnabled) void matchLeaveVenue(matchBusinessId).catch(() => undefined);
    }
    // Start the venue session (one venue at a time: may ask "Switch to …?"). The owner has one too (owner: true, without geofence) so the
    // "Volver al chat" bar shows for them as well; the provider never reads their location nor writes their presence.
    if (matchBusinessId) {
      const started = await venue.startSession({
        businessId: matchBusinessId,
        businessName: business?.name ?? '',
        roomId: rootRoomId,
        tableLabel: route.params.tableLabel,
        matchActive: matchAvailable && gamesEnabled,
        owner: isOwner,
      });
      if (!started) return; // declined to switch: stay at the gate
    }
    // The table of the link is claimed only now: the person is inside. The server also refuses owner and staff.
    confirmEntryTable(proposedTableRef.current, { staff: isOwner || tableVisibility.staff === true, claim: claimMyTable });
    proposedTableRef.current = null;
    setSheet('closed');
  }, [incognitoState, t, geoGate, initialLoading, matchBusinessId, matchAvailable, todAvailable, gamesEnabled, isOwner, venue, business?.name, rootRoomId, route.params.tableLabel, acknowledgeTable, hidingTable, tableSaveFailed, tableVisibility.staff]);

  // "Not now" / back: never return into the order flow (it would loop with the order screens).
  const handleBack = useCallback(() => {
    goBackOrHome(navigation);
  }, [navigation]);

  // Cancel / back on the sheet. With the session open nothing of it is changed; the one exception is "Take part in games"
  // switched off, which was already saved on the account: leave the venue's Match as Enter would.
  const resetTableSwitch = tableVisibility.reset;
  const { resetGate } = geoGate;
  const handleSheetCancel = useCallback(() => {
    proposedTableRef.current = null; // "Not now": the proposed table is never claimed
    if (sheet !== 'first' && matchBusinessId && matchAvailable && !gamesEnabled) {
      setMatchActive(false);
      void matchLeaveVenue(matchBusinessId).catch(() => undefined);
    }
    if (!cancelClosesSheetOnly(sheet)) { handleBack(); return; }
    resetTableSwitch();
    resetGate();
    navigation.setParams({ tableLabel: undefined }); // the table of the link that was not accepted
    setSheet('closed');
  }, [sheet, matchBusinessId, matchAvailable, gamesEnabled, setMatchActive, handleBack, resetTableSwitch, resetGate, navigation]);

  // Golden rule: when the entry gate refuses (outside / no location), the person still gets the menu
  // and — only if the owner enabled it — pick-up orders. The server tells us whether pick-up exists.
  const gateRefused = geoGate.gateStatus !== 'idle' && geoGate.gateStatus !== 'checking';

  // Location denied: if the system will not ask again the button goes to Settings; coming back with the permission
  // granted tries to enter again by itself (utils/locationGate.ts decides what is shown).
  const [permissionBlocked, setPermissionBlocked] = useState(false);
  const permissionDenied = geoGate.gateStatus === 'permission_denied';
  useEffect(() => {
    if (!permissionDenied) return;
    let alive = true;
    void getForegroundPermissionInfo().then((info) => { if (alive) setPermissionBlocked(!info.canAsk); }).catch(() => undefined);
    const sub = AppState.addEventListener('change', (next) => {
      if (next !== 'active') return;
      void getForegroundPermissionInfo().then((info) => {
        if (!alive) return;
        setPermissionBlocked(!info.canAsk);
        if (info.granted) void handleEnter();
      }).catch(() => undefined);
    });
    return () => { alive = false; sub.remove(); };
  }, [permissionDenied, handleEnter]);
  const gateView = locationGateView({
    permission: !permissionDenied ? 'granted' : permissionBlocked ? 'denied' : 'askable',
    reading: geoGate.gateStatus === 'position_error' ? 'error' : 'ok',
  });
  // No GPS fix (timeout / error) is not "you are outside": say so, with Retry.
  const noReading = geoGate.gateStatus === 'position_error';
  const [outsidePickup, setOutsidePickup] = useState(false);
  const refusedBusinessId = room?.business_id ?? null;
  useEffect(() => {
    if (!gateRefused || !refusedBusinessId) return;
    let alive = true;
    void fetchVenueAccess(refusedBusinessId, null).then((access) => {
      if (alive) setOutsidePickup(access.pickupEnabled);
    });
    return () => {
      alive = false;
    };
  }, [gateRefused, refusedBusinessId]);

  // Where the menu button leads (utils/venueMenuTarget): native → the in-app menu as always; web → the public menu in a
  // NEW tab (the embedded one is blocked by jchat.cloud's frame protection and web has no native Stripe), or nothing
  // when the venue has no slug (then the button is hidden).
  const menuTarget = useMemo(
    () => venueMenuTarget({ platform: Platform.OS, menuMode, slug: businessSlug, externalUrl: externalMenuUrl }),
    [menuMode, businessSlug, externalMenuUrl],
  );
  const menuAvailable = menuTarget.kind !== 'none';
  // The menu sheet reported an order: "Pedido enviado" over the chat (the sheet closed itself).
  const [orderSentToast, setOrderSentToast] = useState(false);
  useEffect(() => subscribeMenuOrderSent(() => setOrderSentToast(true)), []);
  // The order placed from the sheet was claimed for me: the claim inserted an order_status notification → refresh the 🔔.
  useEffect(() => subscribeMenuOrderClaimed(() => void refreshNotifications()), [refreshNotifications]);

  const handleMenuPress = useCallback(() => {
    if (menuTarget.kind === 'none') return;
    if (menuTarget.kind === 'external') {
      if (menuTarget.url) void Linking.openURL(menuTarget.url);
      return;
    }
    if (menuTarget.kind === 'web-sheet') {
      // Web: the public menu in a sheet over the chat (it stays mounted behind).
      if (menuTarget.url && businessSlug) navigation.navigate('MenuSheet', { url: menuTarget.url, openUrl: publicMenuUrl(businessSlug), businessName: business?.name });
      return;
    }
    if (!business || !room) return;
    if (menuTarget.kind === 'screen-web-preview' && businessSlug) {
      navigation.navigate('MenuWebPreview', {
        slug: businessSlug,
        businessName: business.name,
        businessId: room.business_id,
        roomId: activeRoomId,
      });
    } else {
      navigation.navigate('Menu', {
        businessId: room.business_id,
        roomId: activeRoomId,
        businessName: business.name,
        slug: businessSlug ?? undefined,
      });
    }
  }, [menuTarget, business, room, activeRoomId, businessSlug, navigation]);

  // The 🍴 button only shows when there is a menu to open (on the web: a slug / external URL).
  const topBarBusiness = useMemo(() => {
    const base = business ?? DEMO_BUSINESS;
    return menuAvailable ? base : { ...base, menu_enabled: false };
  }, [business, menuAvailable]);

  const handleServiceCall = useCallback(() => {
    setServiceSheetVisible(true);
  }, []);

  /**
   * A message insert failed: drop the optimistic bubble and tell the user why. A 42501
   * (RLS) may mean the owner muted them here; ask the server and, if so, say so without
   * offering a retry.
   */
  const handleSendFailure = useCallback(
    async (error: unknown, optimisticId: string, fallbackMessage?: string) => {
      setMessages((prev) => prev.filter((m) => m.id !== optimisticId));
      const err = error as { code?: unknown; status?: unknown; statusCode?: unknown; message?: unknown } | null;
      // 42501 = RLS refused the insert; Storage reports the same refusal as HTTP 403.
      const forbidden =
        err?.code === '42501' ||
        err?.status === 403 ||
        err?.statusCode === '403' ||
        err?.statusCode === 403 ||
        (typeof err?.message === 'string' && /row-level security/i.test(err.message));
      if (forbidden && user?.id) {
        try {
          const { data: muted } = await supabase.rpc('is_muted_in_room', {
            p_room: activeRoomId,
            p_user: user.id,
          });
          if (muted === true) {
            showAlert(t('chatRoom.mutedTitle'), t('chatRoom.mutedMessage'));
            return;
          }
        } catch {
          // fall through to the generic error
        }
      }
      showAlert(t('chatRoom.errorTitle'), limitMessage(error) ?? fallbackMessage ?? t('chatRoom.messageFailed'));
    },
    [user?.id, activeRoomId, t],
  );

  // Web only (no-op on devices, and off while INVITE_TO_APP_ENABLED is false): the notice after the first message sent.
  const invite = useInviteMoment();

  const handleSendText = useCallback(
    async (text: string) => {
      if (!user) return;

      const incognito = enteredIncognito;
      const meta: Record<string, unknown> = incognito?.enabled
        ? { incognito: true, nickname: incognito.nickname }
        : {};

      const optimisticId = `optimistic-${Date.now()}`;
      const optimistic: ChatMessage = {
        id: optimisticId,
        room_id: activeRoomId,
        user_id: user.id,
        body: text,
        type: 'text',
        media_url: null,
        metadata: meta,
        is_system: false,
        created_at: new Date().toISOString(),
        sender_name: incognito?.enabled
          ? incognito.nickname
          : (userNameCacheRef.current.get(user.id) ?? t('chatRoom.fallbackUserName')),
        sender_avatar: incognito?.enabled ? undefined : (userAvatarCacheRef.current.get(user.id) ?? undefined),
      };

      // Inverted list → prepend (index 0 = newest = bottom).
      setMessages((prev) => [optimistic, ...prev]);
      // Born with my photo / name from the cache; if my profile has not loaded yet it is patched in when it does.
      if (!incognito?.enabled) patchSenderRef.current(optimisticId, user.id);
      // Sender always jumps to the bottom (offset 0 in an inverted list).
      isNearBottomRef.current = true;
      setTimeout(() => flatListRef.current?.scrollToOffset({ offset: 0, animated: true }), 50);

      if (!isSupabaseConfigured) return;

      try {
        const { data, error } = await supabase.from('messages').insert({
          room_id: activeRoomId,
          user_id: user.id,
          body: text,
          type: 'text',
          metadata: meta,
          is_system: false,
        }).select('id, room_id, user_id, body, type, media_url, metadata, is_system, created_at').single();

        if (!error && data) {
          // Remove any Realtime-added copy that arrived before the insert resolved,
          // then replace the optimistic with the confirmed row.
          const confirmed = data as ChatMessage;
          setMessages((prev) => settleOptimistic(prev, optimisticId, confirmed));
          invite.trigger('firstMessage');
        } else {
          await handleSendFailure(error, optimisticId);
          return false;
        }
      } catch (sendError) {
        await handleSendFailure(sendError, optimisticId);
        return false;
      }
    },
    [user, activeRoomId, enteredIncognito, handleSendFailure, invite],
  );

  const sendPhotoRef = useRef<((uri: string) => void) | null>(null);

  const handleSendPhoto = useCallback(
    async (uri: string) => {
      if (!user) return;

      const incognito = enteredIncognito;
      const meta: Record<string, unknown> = incognito?.enabled
        ? { incognito: true, nickname: incognito.nickname }
        : {};

      const optimisticId = `optimistic-photo-${Date.now()}`;
      const optimistic: ChatMessage = {
        id: optimisticId,
        room_id: activeRoomId,
        user_id: user.id,
        body: '',
        type: 'photo',
        media_url: uri,
        metadata: meta,
        is_system: false,
        created_at: new Date().toISOString(),
        sender_name: incognito?.enabled
          ? incognito.nickname
          : (userNameCacheRef.current.get(user.id) ?? t('chatRoom.fallbackUserName')),
        sender_avatar: incognito?.enabled ? undefined : (userAvatarCacheRef.current.get(user.id) ?? undefined),
      };

      // Inverted list → prepend (index 0 = newest = bottom).
      setMessages((prev) => [optimistic, ...prev]);
      // Born with my photo / name from the cache; if my profile has not loaded yet it is patched in when it does.
      if (!incognito?.enabled) patchSenderRef.current(optimisticId, user.id);
      // Sender always jumps to the bottom (offset 0 in an inverted list).
      isNearBottomRef.current = true;
      // The photo comes from a native picker/camera modal that is still
      // dismissing when we get here; a single 50ms scroll fires too early and is
      // lost. Fire it across a couple of frames AND after the dismiss settles
      // (~350ms) so the list actually lands on the new photo.
      const scrollPhotoToBottom = () =>
        flatListRef.current?.scrollToOffset({ offset: 0, animated: true });
      requestAnimationFrame(() => requestAnimationFrame(scrollPhotoToBottom));
      setTimeout(scrollPhotoToBottom, 350);

      if (!isSupabaseConfigured) return;

      try {
        // Upload first. If it fails NO message is created (a local file:// path must never
        // be stored in media_url): the optimistic bubble goes away and the user can retry.
        let publicUrl: string;
        try {
          publicUrl = await uploadImage(user.id, uri, 'post-media');
        } catch (uploadErr) {
          console.warn('[ChatRoom] photo upload failed:', uploadErr);
          setMessages((prev) => prev.filter((m) => m.id !== optimisticId));
          void confirm(t('chatRoom.photoUploadFailedTitle'), t('chatRoom.photoUploadFailedMessage'), { confirmText: t('chatRoom.retry'), cancelText: t('actions.cancel', { ns: 'common' }) }).then((accepted) => {
            if (!accepted) return;
            sendPhotoRef.current?.(uri); 
          });
          return;
        }

        const { data, error } = await supabase.from('messages').insert({
          room_id: activeRoomId,
          user_id: user.id,
          body: '',
          type: 'photo',
          media_url: publicUrl,
          metadata: meta,
          is_system: false,
        }).select('id, room_id, user_id, body, type, media_url, metadata, is_system, created_at').single();

        if (!error && data) {
          const confirmed = data as ChatMessage;
          setMessages((prev) => settleOptimistic(prev, optimisticId, confirmed));
          // Upload + insert done (the remote image swaps in here). Re-pin to the
          // newest message if the sender was still at the bottom, so the photo
          // lands even if the earlier scroll raced the picker dismissal.
          if (isNearBottomRef.current) {
            requestAnimationFrame(() =>
              flatListRef.current?.scrollToOffset({ offset: 0, animated: true }),
            );
          }
        } else {
          await handleSendFailure(error, optimisticId);
        }
      } catch (sendError) {
        await handleSendFailure(sendError, optimisticId);
      }
    },
    [user, activeRoomId, enteredIncognito, handleSendFailure, t],
  );
  sendPhotoRef.current = handleSendPhoto;

  // ── Voice note: upload to the private voice-notes bucket, then insert type 'voice' ─
  const handleSendVoice = useCallback(
    async (recording: VoiceRecording) => {
      if (!user) {
        void discardLocalRecording(recording.uri);
        return;
      }
      const incognito = enteredIncognito;
      const meta: Record<string, unknown> = {
        ...(incognito?.enabled ? { incognito: true, nickname: incognito.nickname } : {}),
        duration_s: recording.durationSec,
      };
      const optimisticId = `optimistic-voice-${Date.now()}`;
      const optimistic: ChatMessage = {
        id: optimisticId,
        room_id: activeRoomId,
        user_id: user.id,
        body: '',
        type: 'voice',
        media_url: null, // never the local file:// — the bubble shows a spinner until it is sent
        metadata: meta,
        is_system: false,
        created_at: new Date().toISOString(),
        sender_name: incognito?.enabled
          ? incognito.nickname
          : (userNameCacheRef.current.get(user.id) ?? t('chatRoom.fallbackUserName')),
        sender_avatar: incognito?.enabled ? undefined : (userAvatarCacheRef.current.get(user.id) ?? undefined),
      };
      setMessages((prev) => [optimistic, ...prev]);
      // Born with my photo / name from the cache; if my profile has not loaded yet it is patched in when it does.
      if (!incognito?.enabled) patchSenderRef.current(optimisticId, user.id);
      isNearBottomRef.current = true;
      requestAnimationFrame(() => flatListRef.current?.scrollToOffset({ offset: 0, animated: true }));

      if (!isSupabaseConfigured) {
        void discardLocalRecording(recording.uri);
        return;
      }

      try {
        let path: string;
        try {
          path = await uploadRoomVoice(activeRoomId, user.id, recording.uri);
        } catch (uploadErr) {
          console.warn('[ChatRoom] voice upload failed:', uploadErr);
          await handleSendFailure(uploadErr, optimisticId, toUserMessage(uploadErr, 'errors:app.VOICE_UPLOAD_FAILED'));
          return;
        }

        const { data, error } = await supabase.from('messages').insert({
          room_id: activeRoomId,
          user_id: user.id,
          body: '',
          type: 'voice',
          media_url: path,
          metadata: meta,
          is_system: false,
        }).select('id, room_id, user_id, body, type, media_url, metadata, is_system, created_at').single();

        if (!error && data) {
          const confirmed = data as ChatMessage;
          setMessages((prev) => settleOptimistic(prev, optimisticId, confirmed));
        } else {
          await handleSendFailure(error, optimisticId, toUserMessage(error, 'errors:app.VOICE_UPLOAD_FAILED'));
        }
      } catch (sendError) {
        await handleSendFailure(sendError, optimisticId, toUserMessage(sendError, 'errors:app.VOICE_UPLOAD_FAILED'));
      } finally {
        void discardLocalRecording(recording.uri);
      }
    },
    [user, activeRoomId, enteredIncognito, handleSendFailure, t],
  );

  // ── Sub-room switching ─────────────────────────────────────────────────────

  const handleSelectSubRoom = useCallback((subRoom: SubRoom) => {
    void (async () => {
      // A ban can be limited to one room: don't switch into a room the user is banned from.
      if (await checkBannedFromRoom(subRoom.id)) {
        notifyBanned();
        return;
      }
      setActiveRoomId(subRoom.id);
      oldestTimestampRef.current = null;
      isNearBottomRef.current = true;
      setMessages([]);
      setHasMore(true);
    })();
  }, [checkBannedFromRoom, notifyBanned]);

  const handleSelectProtectedSubRoom = useCallback((subRoom: SubRoom) => {
    setPendingProtectedRoom(subRoom);
    setPasswordSheetVisible(true);
  }, []);

  const handlePasswordSuccess = useCallback(() => {
    setPasswordSheetVisible(false);
    if (pendingProtectedRoom) {
      setUnlockedRoomIds((prev) => new Set([...prev, pendingProtectedRoom.id]));
      handleSelectSubRoom(pendingProtectedRoom);
      setPendingProtectedRoom(null);
    }
  }, [pendingProtectedRoom, handleSelectSubRoom]);

  const handlePasswordClose = useCallback(() => {
    setPasswordSheetVisible(false);
    setPendingProtectedRoom(null);
  }, []);

  // ── Long-press user ────────────────────────────────────────────────────────

  const handleCloseUserSheet = useCallback(() => {
    setUserSheet((prev) => ({ ...prev, visible: false }));
    void refreshBlocks(); // the sheet may have just blocked someone
  }, [refreshBlocks]);

  // ── Tap user → anchored quick card (long-press still opens the full sheet) ──
  const handleUserPress = useCallback(
    (userId: string, displayName: string, anchor: UserAnchor) => {
      // Your own avatar has no actions (follow / DM / block yourself): it opens the short own-profile menu.
      if (userId === user?.id) {
        setOwnMenuOpen(true); // Cambiar foto · Editar perfil · Ver mi perfil
        return;
      }
      const identity = quickCardIdentity(usersInRoomRef.current, userId);
      setQuickCard({ visible: true, userId, userName: identity.nickname ?? displayName, avatarUrl: identity.avatarUrl, anchor });
    },
    [user?.id],
  );

  // Report: the card / action sheet hand the target over, then the reason picker opens
  // (after the closing sheet has gone, so iOS doesn't stack two modals).
  const [reportTarget, setReportTarget] = useState<{ type: 'user' | 'message'; id: string; name: string } | null>(null);
  const [reportVisible, setReportVisible] = useState(false);

  const handleStartReport = useCallback((userId: string, userName: string) => {
    setReportTarget({ type: 'user', id: userId, name: userName });
    setTimeout(() => setReportVisible(true), 350);
  }, []);

  // Long-press on a message of someone else → report / block (the pin option stays for owners and moderators).
  const [msgAction, setMsgAction] = useState<ChatMessage | null>(null);
  const msgActionName = msgAction
    ? (msgAction.sender_name ?? userNameCacheRef.current.get(msgAction.user_id) ?? t('chatRoom.fallbackUserName'))
    : '';

  const handleReportMessage = useCallback(() => {
    const m = msgAction;
    if (!m) return;
    setMsgAction(null);
    setReportTarget({ type: 'message', id: m.id, name: msgActionName });
    setTimeout(() => setReportVisible(true), 350);
  }, [msgAction, msgActionName]);

  const handleBlockAuthor = useCallback(() => {
    const m = msgAction;
    if (!m) return;
    setMsgAction(null);
    void confirm(tc('report.blockTitle', { name: msgActionName }), tc('report.blockMessageRoom'), { confirmText: tc('report.blockConfirm'), cancelText: tc('actions.cancel'), destructive: true }).then((accepted) => {
      if (!accepted) return;
      void blockUser(m.user_id)
        .then(() => {
          // Their messages disappear right away; refreshBlocks makes it permanent for this session.
          setBlockedIds((prev) => new Set(prev).add(m.user_id));
          void refreshBlocks();
        })
        .catch(() => showAlert(tc('actions.errorTitle', { defaultValue: 'Error' }), tc('report.blockError')));
    });
  }, [msgAction, msgActionName, refreshBlocks, tc]);

  const handleCloseQuickCard = useCallback(() => {
    setQuickCard((p) => ({ ...p, visible: false }));
    void refreshBlocks(); // the card may have just blocked someone
  }, [refreshBlocks]);

  // Shared profile/DM handlers — reused by both UserActionSheet and UserQuickCard
  // (each caller closes its own surface first).
  const handleViewProfile = useCallback(
    (userId: string) => {
      // The profile opens as a sheet ON TOP of the chat: the room stays mounted behind it.
      navigation.navigate('ProfileSheet', { userId });
    },
    [navigation],
  );

  // My own photo menu: change it, edit the profile (inside the sheet) or view my profile (the sheet).
  const handleChangeMyPhoto = useCallback(() => {
    if (user?.id) void changeMyAvatar(user.id);
  }, [user?.id]);
  const handleEditMyProfile = useCallback(() => {
    // The sheet first, then EditProfile on top of it: back from EditProfile returns to the sheet.
    navigation.navigate('ProfileSheet');
    navigation.navigate('EditProfile');
  }, [navigation]);
  const handleViewMyProfile = useCallback(() => navigation.navigate('ProfileSheet'), [navigation]);

  // I changed my name / photo (the own-profile menu or EditProfile): my messages show it at once, no reload.
  useEffect(
    () =>
      subscribeMyProfileChanged((change) => {
        if (!user?.id || change.userId !== user.id) return;
        if (venueIdentityRef.current) { void refreshMyName(); return; }
        if (change.displayName !== undefined && change.displayName) userNameCacheRef.current.set(user.id, change.displayName);
        if (change.avatarUrl !== undefined) userAvatarCacheRef.current.set(user.id, change.avatarUrl);
        setSelfRevision((value) => value + 1); // ask the server for the list again
        setMessages((prev) =>
          prev.map((m) =>
            m.user_id === user.id && !m.is_system
              ? {
                  ...m,
                  sender_name: change.displayName !== undefined && change.displayName && !isIncognitoMessage(m) ? change.displayName : m.sender_name,
                  sender_avatar: change.avatarUrl !== undefined && !isIncognitoMessage(m) ? change.avatarUrl ?? undefined : m.sender_avatar,
                }
              : m,
          ),
        );
      }),
    [user?.id, refreshMyName],
  );

  // 💬 in the top bar: the DM inbox is pushed ON TOP of this chat (no reset / popToTop), so ← and the
  // back gesture return here with the room, its scroll position and its Realtime channels intact.
  const handleOpenMessages = useCallback(() => {
    navigation.navigate('DMs', { screen: 'DMInbox' });
  }, [navigation]);

  const handleStartDM = useCallback(
    async (userId: string) => {
      if (!user) return;
      try {
        // start_dm RPC applies the gate (block + whoCanDMMe) server-side.
        const conv = await getOrCreateConversation(user.id, userId);
        navigation.navigate('DMs', {
          screen: 'DMChat',
          params: { conversationId: conv.id, otherUserId: userId },
        });
      } catch (err) {
        if (err instanceof DmGateError) {
          showAlert(t('chatRoom.dmTitle'), err.message); // gated: blocked / nobody / not-follower
          return;
        }
        console.warn('[ChatRoom] start DM error', err);
        showAlert(t('chatRoom.errorTitle'), t('chatRoom.dmOpenError'));
      }
    },
    [user, navigation, t],
  );

  // ── Role resolution ────────────────────────────────────────────────────────

  // Only the business OWNER moderates from the app: the server (migration 179) lets only the
  // owner ban, mute, write moderation logs and pin messages.
  // TODO(staff-moderation): give employees with chat_moderate / chat_ban / chat_pin the
  // 'moderator' role once the server allows staff to do those things.
  const viewerRole: ViewerRole = isOwner ? 'owner' : 'user';

  // ── Chat permissions (offers_manage gate — migration 022) ──────────────────

  const [chatPermissions, setChatPermissions] = useState<ChatPermissions>(EMPTY_PERMISSIONS);

  useEffect(() => {
    // Demo mode: show all features without a backend call.
    if (!isSupabaseConfigured) {
      setChatPermissions((prev) => ({ ...prev, offers_manage: true }));
      return;
    }
    if (!room?.business_id || !user?.id) return;
    void getChatPermissions({ businessId: room.business_id, userId: user.id })
      .then(setChatPermissions);
  }, [room?.business_id, user?.id]);

  // ── Role badge map (Dueño / Staff) ────────────────────────────────────────

  const [roleMap, setRoleMap] = useState<Map<string, ChatRole>>(new Map());

  useEffect(() => {
    if (!room?.business_id) return;
    void getBusinessRoleMap(room.business_id).then(setRoleMap);
  }, [room?.business_id]);

  // ── Pin & Offer & Service sheets (Tasks 2.5 / 2.6 / Tanda C) ────────────────
  const [pinMsg, setPinMsg] = useState<ChatMessage | null>(null);
  const [offerVisible, setOfferVisible] = useState(false);
  const [serviceSheetVisible, setServiceSheetVisible] = useState(false);

  const handleLongPressMessage = useCallback(
    (m: ChatMessage) => {
      // Truth or Dare messages cannot be pinned, edited or deleted from the client: only others' ones open report / block.
      if (isTodMessageType(m.type)) {
        if (m.user_id !== user?.id) setMsgAction(m);
        return;
      }
      const canPin = viewerRole !== 'user';
      // Own and system messages: only the pin option, and only for owners / moderators (spec 2.5).
      if (m.is_system || m.user_id === user?.id) {
        if (canPin) setPinMsg(m);
        return;
      }
      setMsgAction(m);
    },
    [viewerRole, user?.id],
  );

  const sheetRooms = useMemo(
    () => subRooms.map((r) => ({ id: r.id, name: r.name })),
    [subRooms],
  );

  // ── Infinite scroll — load older on reaching the end (top, inverted) ───────

  const handleLoadOlder = useCallback(() => {
    if (!hasMore || loadingMessages || !isSupabaseConfigured) return;
    const before = oldestTimestampRef.current;
    if (before) {
      void loadMessages(activeRoomId, before);
    }
  }, [hasMore, loadingMessages, activeRoomId, loadMessages]);

  const handleMessageListScroll = useCallback(
    (event: NativeSyntheticEvent<NativeScrollEvent>) => {
      // Inverted list: offset 0 is the bottom (newest). Near the bottom = small offset.
      isNearBottomRef.current =
        event.nativeEvent.contentOffset.y <= AUTOSCROLL_BOTTOM_THRESHOLD;
    },
    [],
  );

  // ── FlatList key extractor + render ───────────────────────────────────────

  const keyExtractor = useCallback((item: ChatMessage) => item.id, []);

  // ── Truth or Dare: re-read signal for the rounds strip, name lookup and scroll-to-card ──
  const todRefreshKey = useMemo(
    () =>
      messages
        .filter((m) => m.type === 'tod_round')
        .map((m) => `${m.id}:${String(m.metadata.status ?? '')}:${String(m.metadata.plays ?? '')}`)
        .join('|'),
    [messages],
  );
  const resolveTodName = useCallback((id: string) => userNameCacheRef.current.get(id), []);
  const goToTodMessage = useCallback(
    (messageId: string) => {
      const index = visibleMessages.findIndex((m) => m.id === messageId);
      if (index < 0) return; // older than the page that is loaded: nothing to scroll to
      try {
        flatListRef.current?.scrollToIndex({ index, animated: true, viewPosition: 0.5 });
      } catch {
        // not measurable yet: onScrollToIndexFailed takes over
      }
    },
    [visibleMessages],
  );

  const renderMessage = useCallback(
    ({ item }: { item: ChatMessage }) => (
      <MessageBubble
        message={item}
        isOwn={item.user_id === user?.id}
        theme={chatTheme}
        authorRole={roleMap.get(item.user_id) ?? null}
        onPressUser={handleUserPress}
        onPressOwnAvatar={() => setOwnMenuOpen(true)}
        onLongPressMessage={handleLongPressMessage}
        onImagePress={setViewerImage}
        onOrderNow={menuAvailable ? handleMenuPress : undefined}
      />
    ),
    [user?.id, chatTheme, roleMap, handleUserPress, handleLongPressMessage, handleMenuPress, menuAvailable],
  );

  // ── Pre-entry incognito gate modal ─────────────────────────────────────────

  if (sheetOpen) {
    const finePrintFixed = finePrintPinned(fontScale, windowHeight);
    const finePrint = (
      <View style={gateStyles.finePrint}>
        <EntryLegalLine language={sheetLang} />
        {/* Why the location is asked (read BEFORE tapping Enter, which triggers the permission prompt). */}
        <Text testID="chat-geo-why" style={[gateStyles.geoWhy, { color: themeColors.textSecondary }]}>
          {gt('chatRoom.geoWhyShort', { business: business?.name ?? gt('chatRoom.chatRoomFallback') })}
        </Text>
        <Text testID="chat-retention-24h" style={[gateStyles.geoWhy, { color: themeColors.textSecondary }]}>
          {gt('chatRoom.retention24h')}
        </Text>
      </View>
    );
    return (
      <SafeAreaView style={[gateStyles.safeArea, { backgroundColor: themeColors.bgBase }]}>
        <AppModal
          visible={screenFocused}
          transparent
          animationType="slide"
          onRequestClose={handleSheetCancel}
          statusBarTranslucent
        >
          <View style={gateStyles.overlay}>
            {/* key: a text size changed with the sheet open has to measure every line again, or they stay cut. */}
            <View key={`entry-sheet-${fontScale}`} style={[gateStyles.sheet, { backgroundColor: themeColors.bgSurface, borderTopColor: themeColors.borderSubtle, paddingBottom: Math.max(24, gateInsets.bottom + 12), gap: sheetGap(windowHeight) }]}>
              {/* Drag handle */}
              <View style={[gateStyles.handle, { backgroundColor: themeColors.borderSubtle }]} />

              {!gateRefused && (
                // Title, subtitle, notice and incognito scroll together (large text); Enter / Cancel stay pinned below.
                <ScrollView style={gateStyles.gateScroll} contentContainerStyle={gateStyles.gateScrollContent} showsVerticalScrollIndicator={false}>
                  {/* Business name / room title; the sheet's ES | EN selector sits top-right of this row */}
                  <View style={gateStyles.titleWrap}>
                    {business?.icon_url ? (
                      // The owner's uploaded icon next to the name (the emoji stays inline in the title when there is none).
                      <View style={[gateStyles.roomTitleRow, gateStyles.titleWithSelector]}>
                        <BusinessIcon iconUrl={business.icon_url} emoji={business.icon_emoji} size={36} radius={10} />
                        <Text style={[gateStyles.roomTitle, { color: themeColors.textPrimary, flexShrink: 1 }]}>
                          {business.name ?? gt('chatRoom.chatRoomFallback')}
                        </Text>
                      </View>
                    ) : (
                      <Text style={[gateStyles.roomTitle, { color: themeColors.textPrimary }, gateStyles.titleWithSelector]}>
                        {business?.icon_emoji ?? '🏪'}{' '}
                        {business?.name ?? gt('chatRoom.chatRoomFallback')}
                      </Text>
                    )}
                    <View style={gateStyles.langSlot}>
                      <LanguageSelector value={sheetLang} onChange={setSheetLang} label={gtMatch('entry.langA11y')} />
                    </View>
                  </View>
                  <Text style={[gateStyles.roomSub, { color: themeColors.textSecondary }]}>
                    {gt('chatRoom.gateSubtitle')}
                  </Text>
                  {!finePrintFixed ? finePrint : null}
                  {venueIdentity ? (
                    <VenueNameRow
                      name={rowName(venueIdentity)}
                      avatarUrl={(user?.id ? userAvatarCacheRef.current.get(user.id) : undefined) ?? null}
                      language={sheetLang}
                      onChange={() => setNameSheetOpen(true)}
                    />
                  ) : null}

                  {/* One card with the switches, then the safety points */}
                  <MatchEntryNotice
                    full={matchNoticeFull}
                    matchAvailable={matchAvailable}
                    todAvailable={todAvailable}
                    gamesEnabled={gamesEnabled}
                    onGamesEnabledChange={handleGamesEnabledChange}
                    table={tableChoice}
                    language={sheetLang}
                  />

                  {/* IncognitoToggle */}
                  {INCOGNITO_ENABLED && (
                    <IncognitoToggle
                      t={gt}
                      value={incognitoState}
                      onChange={setIncognitoState}
                      error={incognitoError}
                    />
                  )}
                </ScrollView>
              )}

              {/* Terms, the why of the location and the 24 h note: fixed here, always readable without scrolling. */}
              {!gateRefused && finePrintFixed ? finePrint : null}

              {/* Enter button — or the geofence gate status/retry (épica geocerca Fase 3.2).
                  Disabled while initialLoading: owner detection needs business.owner_id
                  loaded first, so a fast tap can't race past it (see handleEnter's guard). */}
              {geoGate.gateStatus === 'idle' && (
                <Pressable
                  testID="chat-enter"
                  onPress={handleEnter}
                  disabled={initialLoading}
                  accessibilityRole="button"
                  accessibilityLabel={gt('chatRoom.enterRoomA11y')}
                  style={({ pressed }) => [
                    gateStyles.enterBtn,
                    { backgroundColor: themeColors.brandFill, opacity: initialLoading ? 0.6 : 1 },
                    pressed && gateStyles.enterBtnPressed,
                  ]}
                >
                  <Text style={[gateStyles.enterBtnLabel, { color: palette.onBrand }]}>
                    {gtMatch('entry.enter')}
                  </Text>
                </Pressable>
              )}

              {geoGate.gateStatus === 'checking' && (
                <View style={gateStyles.geoStatus}>
                  <Spinner size="small" color={themeColors.brandText} />
                  <Text style={[gateStyles.geoStatusText, { color: themeColors.textSecondary }]}>
                    {gt('chatRoom.geoVerifying')}
                  </Text>
                </View>
              )}

              {gateRefused && (
                <View style={gateStyles.outsideWrap}>
                  <View style={[gateStyles.outsideIcon, { backgroundColor: themeColors.bgElevated }]}>
                    <IconMapPin size={30} color={themeColors.brandText} strokeWidth={2} />
                  </View>
                  <Text style={[gateStyles.outsideTitle, { color: themeColors.textPrimary }]}>
                    {permissionDenied
                      ? gt('chatRoom.geoPermissionTitle')
                      : noReading
                      ? gt('chatRoom.geoNoReadingTitle')
                      : gt('chatRoom.geoOutsideTitle', { business: business?.name ?? gt('chatRoom.chatRoomFallback') })}
                  </Text>
                  <Text style={[gateStyles.outsideBody, { color: themeColors.textSecondary }]}>
                    {permissionDenied && permissionBlocked
                      ? gt('chatRoom.geoPermissionBlockedBody', { business: business?.name ?? gt('chatRoom.chatRoomFallback') })
                      : geoGate.gateStatus === 'permission_denied'
                      ? gt('chatRoom.geoWhy', { business: business?.name ?? gt('chatRoom.chatRoomFallback') })
                      : geoGate.gateStatus === 'outside_radius'
                        ? gt('chatRoom.geoOutsideRadius', { distance: formatDistanceM(geoGate.outsideDistanceM ?? 0) })
                        : noReading
                          ? gt('chatRoom.geoNoReadingBody')
                          : gt('chatRoom.geoUnavailable')}
                  </Text>
                  {Platform.OS === 'web' && geoGate.gateStatus === 'permission_denied' ? (
                    <Text style={[gateStyles.outsideBody, { color: themeColors.textSecondary }]}>
                      {gt('geo.webPermissionHint')}
                    </Text>
                  ) : null}
                  <View style={gateStyles.outsideButtons}>
                    <Pressable
                      testID="chat-geo-retry"
                      onPress={gateView.button === 'openSettings' ? () => { Linking.openSettings().catch(() => undefined); } : handleEnter}
                      accessibilityRole="button"
                      style={({ pressed }) => [gateStyles.outsideBtn, { backgroundColor: themeColors.brandFill, opacity: pressed ? 0.82 : 1 }]}
                    >
                      <Text style={[gateStyles.outsideBtnLabel, { color: palette.onBrand }]} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.8}>
                        {gateView.button === 'openSettings' ? gt('chatRoom.geoOpenSettings') : geoGate.gateStatus === 'permission_denied' ? gt('chatRoom.geoAllowLocation') : gt('chatRoom.geoRetry')}
                      </Text>
                    </Pressable>
                    {menuAvailable ? (
                    <Pressable
                      testID="chat-geo-menu"
                      onPress={handleMenuPress}
                      accessibilityRole="button"
                      style={({ pressed }) => [gateStyles.outsideBtn, { borderWidth: 1, borderColor: themeColors.borderSubtle, opacity: pressed ? 0.82 : 1 }]}
                    >
                      <Text style={[gateStyles.outsideBtnLabel, { color: themeColors.textPrimary }]} numberOfLines={1} adjustsFontSizeToFit minimumFontScale={0.8}>
                        {outsidePickup ? gt('chatRoom.geoMenuAndPickup') : gt('chatRoom.geoViewMenu')}
                      </Text>
                    </Pressable>
                    ) : null}
                  </View>
                </View>
              )}

              {/* Cancel */}
              <Pressable
                testID="chat-entry-cancel"
                onPress={handleSheetCancel}
                hitSlop={8}
                accessibilityRole="button"
                style={gateStyles.cancelWrap}
              >
                <Text style={[gateStyles.cancelText, { color: themeColors.textSecondary }]}>
                  {gtMatch('entry.notNow')}
                </Text>
              </Pressable>
            </View>
          </View>
          {venueIdentity && room ? (
            <VenueNameSheet
              visible={nameSheetOpen}
              businessId={room.business_id}
              venueName={business?.name ?? gt('chatRoom.chatRoomFallback')}
              identity={venueIdentity}
              profileName={profileName}
              language={sheetLang}
              onClose={() => setNameSheetOpen(false)}
            />
          ) : null}
        </AppModal>

        {/* Background placeholder behind modal */}
        <View style={[gateStyles.bgPlaceholder, { backgroundColor: themeColors.bgBase }]}>
          {initialLoading && (
            <Spinner size="large" color={themeColors.brandText} />
          )}
        </View>
      </SafeAreaView>
    );
  }

  // ── Loading state ──────────────────────────────────────────────────────────

  if (initialLoading) {
    return (
      <View style={[loadStyles.container, { backgroundColor: chatTheme.bg }]}>
        <Spinner size="large" color={chatTheme.accent} />
      </View>
    );
  }

  // ── Main chat UI ───────────────────────────────────────────────────────────

  return (
    <TodChatProvider
      businessId={matchBusinessId}
      businessName={business?.name ?? ''}
      userId={user?.id ?? null}
      enabled={todActive && !isOwner}
    >
    <View ref={containerRef} collapsable={false} style={[chatStyles.container, { backgroundColor: chatTheme.bg }]} onLayout={measureComposer}>
      {/* ── Top bar ─────────────────────────────────────────────────────── */}
      <ChatTopBar
        business={topBarBusiness}
        activeCount={activeCount}
        theme={chatTheme}
        usersInRoom={usersInRoom}
        onBack={handleBack}
        onMenuPress={handleMenuPress}
        onMessagesPress={handleOpenMessages}
        hasUnreadDms={hasUnreadDms}
        onBellPress={() => setBellOpen(true)}
        unreadCount={unreadCount}
        onMorePress={!entryVisible ? () => setMoreOpen(true) : undefined}
        moreButtonRef={moreButtonRef}
        onUserPress={handleUserPress}
        onGalleryPress={toggleGallery}
        galleryOpen={galleryOpen}
        onLayout={(event) => setTopBarBottom(event.nativeEvent.layout.y + event.nativeEvent.layout.height)}
      >
        {/* Sub-room tabs */}
        <SubRoomTabs
          rooms={subRooms}
          activeRoomId={activeRoomId}
          theme={chatTheme}
          unlockedRoomIds={unlockedRoomIds}
          onSelect={handleSelectSubRoom}
          onSelectProtected={handleSelectProtectedSubRoom}
        />
      </ChatTopBar>

      <ReconnectingBanner
        visible={channelReconnecting}
        textColor={chatTheme.tabInactive}
        backgroundColor={chatTheme.topBg}
        borderColor={chatTheme.border}
      />
      <InlineRetryRow
        visible={loadError !== null}
        message={t('chatRoom.loadMessagesError')}
        onRetry={() => void loadMessages(activeRoomId, loadError?.before)}
        textColor={chatTheme.bubbleInText}
        accentColor={chatTheme.accent}
        backgroundColor={chatTheme.topBg}
        borderColor={chatTheme.border}
      />

      {/* Truth or Dare: strip of active rounds of THIS room, right under the room tabs (hidden when there are none). */}
      <TodRoundsBar
        roomId={activeRoomId}
        businessId={room?.business_id ?? null}
        enabled={todActive && !isOwner}
        refreshKey={todRefreshKey}
        theme={chatTheme}
        resolveName={resolveTodName}
        onGoToMessage={goToTodMessage}
      />

      {/* Pinned banner — sticky below the sub-room tabs (Task 2.5). */}
      <PinnedBanner
        roomId={activeRoomId}
        theme={chatTheme}
        canUnpin={viewerRole !== 'user'}
      />

      {/* The venue presence lapsed (e.g. the phone was locked a while): a discreet "Reconnecting…" until a good
          reading inside renews it. Never an expulsion — only a confirmed exit ends the session (useGeofenceGate). */}
      {(geoGate.reconnecting || venue.reconnecting) && (
        <View
          accessibilityLiveRegion="polite"
          style={[chatStyles.geoReconnectingBanner, { backgroundColor: themeColors.bgSurface, borderBottomColor: themeColors.borderSubtle }]}
        >
          <Text style={[chatStyles.geoReconnectingText, { color: themeColors.textSecondary }]}>{t('chatRoom.geoReconnecting')}</Text>
        </View>
      )}
      {/* TODO(Task 2.5/2.6): wire PinMessageSheet (message long-press) + CreateOfferSheet
          (AttachmentPanel Offer) + OfferCard render in MessageBubble offer case. */}

      {/* ── Messages list ────────────────────────────────────────────────── */}
      <KeyboardAvoidingView
        // Web has no keyboard events: useVisualViewportInset lifts the input instead (0 on iOS / Android).
        enabled={Platform.OS !== 'web'}
        style={[chatStyles.flex, webKeyboardInset > 0 ? { paddingBottom: webKeyboardInset } : null]}
        // 'padding' on Android too, not 'height': 'height' feeds its own previous result back into the next one
        // (bottom = state.bottom + frame bottom - keyboard top) and the avatar strip that hides while the keyboard is up
        // changes the frame, so an IME that reports a keyboard of height <= 0 (Gboard floating / handwriting toolbar,
        // hardware keyboard, Android 15 emulator images) made the list re-layout forever and the field could not be typed in.
        // 'padding' is a pure function of the keyboard top, so it settles; with a docked keyboard it lifts the bar the same.
        behavior="padding"
        keyboardVerticalOffset={0}
        // While the gallery is open screen readers stay on it (it is modal): the chat underneath is hidden from them.
        importantForAccessibility={galleryOpen ? 'no-hide-descendants' : 'auto'}
        accessibilityElementsHidden={galleryOpen}
        {...(Platform.OS === 'web' ? ({ 'aria-hidden': galleryOpen || undefined } as object) : null)}
      >
        <FlatList
          ref={flatListRef}
          inverted
          data={visibleMessages}
          keyExtractor={keyExtractor}
          renderItem={renderMessage}
          contentContainerStyle={chatStyles.listContent}
          showsVerticalScrollIndicator={false}
          onScroll={handleMessageListScroll}
          scrollEventThrottle={16}
          onScrollToIndexFailed={(info) => {
            // Only the Truth or Dare strip scrolls to a card; if the row is not measured yet, go near it.
            flatListRef.current?.scrollToOffset({ offset: info.averageItemLength * info.index, animated: true });
          }}
          keyboardShouldPersistTaps="handled"
          // Inverted: data is DESC (index 0 = newest = bottom). The "end" of the
          // list is the top (older messages) → load older on onEndReached.
          onEndReached={handleLoadOlder}
          onEndReachedThreshold={0.2}
          // Inverted → the footer renders at the TOP, where older pages appear.
          ListFooterComponent={
            loadingMessages ? (
              <View style={chatStyles.loadingHeader}>
                <Spinner size="small" color={chatTheme.accent} />
              </View>
            ) : null
          }
          ListEmptyComponent={
            !loadingMessages ? (
              <View style={chatStyles.emptyState}>
                <Text style={[chatStyles.emptyText, { color: chatTheme.tabInactive }]}>
                  {t('chatRoom.emptyState')}
                </Text>
              </View>
            ) : null
          }
        />

        {/* Web only (null on devices, off with INVITE_TO_APP_ENABLED=false): in the layout, so it never covers the composer. */}
        <OpenInAppBanner />

        {/* ── Chat input ───────────────────────────────────────────────── */}
        <View ref={composerRef} collapsable={false} onLayout={measureComposer}>
        <ChatInput
          theme={chatTheme}
          onSendText={handleSendText}
          onSendPhoto={handleSendPhoto}
          onSendVoice={handleSendVoice}
          onMenuPress={menuAvailable ? handleMenuPress : undefined}
          onServiceCall={handleServiceCall}
          onOfferPress={() => setOfferVisible(true)}
          canCreateOffer={chatPermissions.offers_manage}
          gamesAvailable={gamesAvailable}
          games={panelGames}
          onGamePress={handleGamePress}
          onScanQr={() => setQrScannerVisible(true)}
        />
        </View>
      </KeyboardAvoidingView>

      {/* ── Match venue QR scanner (instant presence) ────────────────────── */}
      {Platform.OS !== 'web' && (
        <MatchQrScanner
          visible={qrScannerVisible}
          onToken={handleQrToken}
          onClose={() => setQrScannerVisible(false)}
        />
      )}

      {/* ── Password entry sheet ─────────────────────────────────────────── */}
      {pendingProtectedRoom && (
        <PasswordEntrySheet
          roomId={pendingProtectedRoom.id}
          visible={passwordSheetVisible}
          onSuccess={handlePasswordSuccess}
          onClose={handlePasswordClose}
        />
      )}

      {/* ── Fullscreen image viewer (pinch 1x–4x, double tap, tap outside / swipe down / X to close) ── */}
      <ImageViewerModal visible={viewerImage != null} uri={viewerImage} onClose={() => setViewerImage(null)} />

      {/* ── UserActionSheet ───────────────────────────────────────────────── */}
      <UserActionSheet
        visible={userSheet.visible}
        targetUserId={userSheet.userId}
        targetName={userSheet.userName}
        businessId={room?.business_id ?? DEMO_BUSINESS.id}
        roomId={activeRoomId}
        viewerRole={viewerRole}
        onViewProfile={(userId) => {
          handleCloseUserSheet();
          handleViewProfile(userId);
        }}
        onDM={(userId) => {
          handleCloseUserSheet();
          void handleStartDM(userId);
        }}
        giftAvailable={sheetGift.available}
        onSendGift={(userId, userName) => {
          handleCloseUserSheet();
          setGiftTarget({ id: userId, name: userName });
        }}
        onRemove={(userId) => {
          // Optimistically hide; presence sync catches up when they leave.
          setHiddenUserIds((prev) => new Set(prev).add(userId));
        }}
        onBanned={(userId) => {
          setHiddenUserIds((prev) => new Set(prev).add(userId));
        }}
        onReport={handleStartReport}
        onClose={handleCloseUserSheet}
      />

      {/* ── UserQuickCard (tap on avatar/name) ────────────────────────────── */}
      <UserQuickCard
        visible={quickCard.visible}
        targetUserId={quickCard.userId}
        targetName={quickCard.userName}
        targetAvatar={quickCard.avatarUrl}
        anchor={quickCard.anchor}
        targetHandle={profileCache.handles.get(quickCard.userId) ?? null}
        onViewProfile={handleViewProfile}
        onDM={handleStartDM}
        onOpenFull={(userId, userName) => {
          handleCloseQuickCard();
          setUserSheet({ visible: true, userId, userName });
        }}
        viewerIsOwner={viewerRole !== 'user'}
        giftAvailable={quickGift.available}
        onSendGift={(userId, userName) => {
          handleCloseQuickCard();
          setGiftTarget({ id: userId, name: userName });
        }}
        onReport={handleStartReport}
        onClose={handleCloseQuickCard}
      />

      {/* ── Report reason picker ──────────────────────────────────────────── */}
      <ReportReasonSheet
        visible={reportVisible}
        targetName={reportTarget?.name ?? ''}
        contentType={reportTarget?.type ?? 'user'}
        contentId={reportTarget?.id ?? ''}
        onClose={() => setReportVisible(false)}
      />

      {/* ── Long-press on a message of someone else: report / block ───────── */}
      <MessageActionSheet
        visible={msgAction !== null}
        authorName={msgActionName}
        onReport={handleReportMessage}
        onBlock={handleBlockAuthor}
        onPin={msgAction && viewerRole !== 'user' && !isTodMessageType(msgAction.type) ? () => { const m = msgAction; setMsgAction(null); setPinMsg(m); } : undefined}
        onClose={() => setMsgAction(null)}
      />

      {/* ── Pin message sheet (Task 2.5) ──────────────────────────────────── */}
      {pinMsg && (
        <PinMessageSheet
          visible={!!pinMsg}
          message={{ id: pinMsg.id, previewText: (pinMsg.body ?? '').slice(0, 120) }}
          roomId={activeRoomId}
          rooms={sheetRooms}
          pinnedBy={user?.id ?? ''}
          theme={chatTheme}
          onClose={() => setPinMsg(null)}
          onPinned={() => {
            setPinMsg(null);
            void loadMessages(activeRoomId);
          }}
        />
      )}

      {/* ── Create offer sheet (Task 2.6) ─────────────────────────────────── */}
      <CreateOfferSheet
        visible={offerVisible}
        businessId={room?.business_id ?? DEMO_BUSINESS.id}
        roomId={activeRoomId}
        rooms={sheetRooms}
        createdBy={user?.id ?? ''}
        theme={chatTheme}
        onClose={() => setOfferVisible(false)}
        onCreated={() => {
          setOfferVisible(false);
          void loadMessages(activeRoomId);
        }}
      />

      {giftTarget && room?.business_id ? (
        <GiftSheet
          visible
          onClose={() => setGiftTarget(null)}
          businessId={room.business_id}
          venueName={business?.name ?? ''}
          recipient={giftTarget}
          onSent={() => {
            setGiftTarget(null);
            showAlert(t('gift.sentTitle'), t('gift.sentBody'));
          }}
        />
      ) : null}
      <ChatNotificationsSheet
        visible={bellOpen}
        onClose={() => setBellOpen(false)}
        notifications={visibleNotifications}
        textFor={notificationTextFor}
        onMarkRead={(id) => void markNotificationRead(id)}
        onMarkAllRead={markAllNotificationsRead}
        onUndoMarkAll={(ids) => void undoMarkAllNotifications(ids)}
        onOpenRoute={handleOpenNotificationRoute}
        pinnedOrders={pinnedOrders}
      />
      {orderSentToast ? (
        <InlineToast testID="menu-order-sent" message={tPos('menuSheet.orderSent')} onDismiss={() => setOrderSentToast(false)} bottom={96} />
      ) : null}
      <ProfileMenuHint visible={profileHint.visible} anchorRef={moreButtonRef} onDismiss={profileHint.dismiss} />
      <OwnProfileMenu
        visible={ownMenuOpen}
        onClose={() => setOwnMenuOpen(false)}
        onChangePhoto={handleChangeMyPhoto}
        onEditProfile={handleEditMyProfile}
        onViewProfile={handleViewMyProfile}
      />
      <ChatMoreSheet
        visible={moreOpen}
        onClose={() => setMoreOpen(false)}
        isOwner={isOwner}
        inVenue={venue.session?.roomId === rootRoomId}
        onMyProfile={handleViewMyProfile}
        onMyOrders={() => navigation.navigate('MyOrders')}
        onAskHelp={() => setServiceSheetVisible(true)}
        onLeaveVenue={handleLeaveVenue}
        onOwnerSettings={() => navigation.navigate('Settings')}
        onVenueName={venueIdentity ? () => setNameSheetOpen(true) : undefined}
      />
      {venueIdentity && room ? (
        <VenueNameSheet
          visible={nameSheetOpen}
          businessId={room.business_id}
          venueName={business?.name ?? ''}
          identity={venueIdentity}
          profileName={profileName}
          language={clashSheetLang ?? matchLanguage}
          onClose={() => { setNameSheetOpen(false); setClashSheetLang(null); }}
        />
      ) : null}
      {showTableNotice && tableChoice ? (
        <TableNoticeSheet table={tableChoice} language={matchLanguage} onDone={() => void acknowledgeTable().then((ok) => { if (!ok) tableSaveFailed(); })} onDismiss={hidingTable ? () => void acknowledgeTable().then((ok) => { if (!ok) tableSaveFailed(); }) : dismissTableNotice} />
      ) : null}
      <ServiceCallSheet
        visible={serviceSheetVisible}
        roomId={activeRoomId}
        businessId={room?.business_id ?? DEMO_BUSINESS.id}
        userId={user?.id ?? ''}
        theme={chatTheme}
        onClose={() => setServiceSheetVisible(false)}
      />
      {galleryOpen && topBarBottom > 0 && galleryComposerHeight !== null ? (
        <PeopleGalleryPanel
          people={usersInRoom}
          meId={user?.id}
          top={topBarBottom}
          bottom={galleryComposerHeight}
          theme={chatTheme}
          onClose={closeGallery}
          onPressPerson={handleUserPress}
        />
      ) : null}
    </View>
    </TodChatProvider>
  );
}

// ── Styles ─────────────────────────────────────────────────────────────────────

const gateStyles = StyleSheet.create({
  geoWhy: { fontSize: 12, lineHeight: 17, textAlign: 'center' },
  finePrint: { gap: 4 },
  outsideWrap: { alignItems: 'center', gap: 12, paddingTop: 8 },
  outsideIcon: { width: 64, height: 64, borderRadius: 32, alignItems: 'center', justifyContent: 'center' },
  outsideTitle: { fontSize: 20, fontWeight: '700', textAlign: 'center' },
  outsideBody: { fontSize: 15, lineHeight: 21, textAlign: 'center', marginBottom: 4 },
  outsideButtons: { alignSelf: 'stretch', gap: 12 },
  outsideBtn: { alignSelf: 'stretch', minHeight: 52, borderRadius: 14, alignItems: 'center', justifyContent: 'center', paddingHorizontal: 16 },
  outsideBtnLabel: { fontSize: 16, fontWeight: '700', textAlign: 'center' },
  safeArea: {
    flex: 1,
  },
  overlay: {
    flex: 1,
    justifyContent: 'flex-end',
    backgroundColor: palette.scrimMedium,
  },
  sheet: {
    borderTopLeftRadius: 20,
    borderTopRightRadius: 20,
    borderTopWidth: 1,
    paddingHorizontal: 24,
    paddingTop: 12,
    paddingBottom: 48,
    gap: 16,
    maxHeight: '92%',
  },
  handle: {
    width: 36,
    height: 4,
    borderRadius: 2,
    alignSelf: 'center',
    marginBottom: 8,
  },
  gateScroll: { flexShrink: 1 },
  roomTitleRow: { alignItems: 'center', flexDirection: 'row', gap: 10, justifyContent: 'center' },
  titleWrap: { justifyContent: 'center', minHeight: 44 },
  // Room for the selector (44 pt wide x2) so a long name never runs under it.
  titleWithSelector: { marginHorizontal: 100 },
  langSlot: { position: 'absolute', right: 0, top: 0 },
  gateScrollContent: { gap: 16 },
  roomTitle: {
    fontSize: 20,
    fontWeight: '700',
    textAlign: 'center',
  },
  roomSub: {
    fontSize: 14,
    textAlign: 'center',
    lineHeight: 20,
    marginTop: -8,
  },
  enterBtn: {
    borderRadius: 14,
    paddingVertical: 15,
    alignItems: 'center',
    justifyContent: 'center',
    minHeight: 50,
    marginTop: 4,
  },
  enterBtnPressed: {
    opacity: 0.82,
  },
  enterBtnLabel: {
    fontSize: 16,
    fontWeight: '700',
    letterSpacing: 0.2,
  },
  cancelWrap: {
    alignItems: 'center',
    marginTop: -4,
  },
  cancelText: {
    fontSize: 15,
  },
  geoStatus: {
    alignItems: 'center',
    gap: 10,
    marginTop: 4,
  },
  geoStatusText: {
    fontSize: 14,
    textAlign: 'center',
    lineHeight: 20,
  },
  bgPlaceholder: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
});

const loadStyles = StyleSheet.create({
  container: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
});

const chatStyles = StyleSheet.create({
  container: {
    flex: 1,
  },
  geoReconnectingBanner: {
    paddingVertical: 4,
    paddingHorizontal: 14,
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  geoReconnectingText: {
    fontSize: 12,
    fontWeight: '500',
    textAlign: 'center',
  },
  flex: {
    flex: 1,
  },
  listContent: {
    paddingVertical: 8,
    flexGrow: 1,
    // justifyContent: 'flex-end' removed — for long content (> viewport) it has
    // no effect on scroll math but can cause subtle interference with scrollToEnd.
    // Short conversations look fine starting from the top; the app snaps to the
    // bottom via scrollToEnd on mount anyway.
  },
  loadingHeader: {
    paddingVertical: 12,
    alignItems: 'center',
  },
  emptyState: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    paddingTop: 80,
  },
  emptyText: {
    fontSize: 15,
    textAlign: 'center',
  },
});
