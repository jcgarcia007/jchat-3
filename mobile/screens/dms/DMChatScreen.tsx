/**
 * JChat 3.0 — DM Chat Screen (Task 1.12)
 *
 * Full direct-message chat between two users.
 *
 * Features:
 *   - Inverted FlatList showing newest messages at the bottom
 *   - In/out bubbles styled the same as chat rooms
 *   - Read receipts via single check (sent) / double check (read) marks
 *   - Text composer + photo picker (expo-image-picker) + voice note stub
 *   - Realtime subscription for incoming messages — unsubscribes on unmount
 *   - markRead called on screen open (stamps read_at on received messages)
 *
 * TODOs:
 *   - TODO(expo-av not installed): voice recording — stubbed with an alert
 *   - TODO(Task 1.13): respect read-receipts privacy setting before showing ticks
 *   - Blocking / reporting: long-press a received message, or the ⋯ menu of the header (migrations 212 / 213)
 */

import React, {
  useCallback,
  useEffect,
  useRef,
  useState,
} from 'react';
import {
  ActionSheetIOS,
  Dimensions,
  FlatList,
  Image,
  Keyboard,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native';
import { Spinner } from '../../components/common/Spinner';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { useFocusEffect, useNavigation, useRoute } from '@react-navigation/native';
import type { NativeStackNavigationProp } from '@react-navigation/native-stack';
import type { RouteProp } from '@react-navigation/native';
import * as ImagePicker from 'expo-image-picker';
import {
  IconArrowLeft,
  IconCheck,
  IconChecks,
  IconDots,
  IconGift,
  IconMicrophone,
  IconPhoto,
  IconSend,
} from '@tabler/icons-react-native';
import { ImageViewerModal } from '../../components/ImageViewerModal';

import { useAuth } from '../../context/AuthContext';
import { useThemeColors } from '../../theme/colors';
import { palette } from '../../theme/tokens';
import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { useResilientChannel } from '../../hooks/useResilientChannel';
import { ReconnectingBanner } from '../../components/common/ReconnectingBanner';
import { mergeMessages } from '../../utils/mergeMessages';
import {
  listMessages,
  markRead,
  sendMessage,
  uploadDmPhoto,
  resolveDmMediaUrl,
  type DmMessageRow,
} from '../../services/dms';
import type { DMStackParamList } from '../../navigation/DMStack';
import { VoiceBubble } from '../../components/common/VoiceBubble';
import { GiftCard } from '../../components/gift/GiftCard';
import { GiftSheet } from '../../components/gift/GiftSheet';
import { useGiftAvailable } from '../../hooks/useGiftAvailable';
import { VoiceRecorderBar } from '../../components/common/VoiceRecorderBar';
import { canRecordVoice } from '../../services/webVoice';
import { useVisualViewportInset } from '../../hooks/useVisualViewportInset';
import { useComposerFit } from '../../hooks/useComposerFit';
import { useComposerBottomPadding } from '../../hooks/useComposerBottomPadding';
import { retryWithTimeout } from '../../utils/retryWithTimeout';
import type { VoiceRecording } from '../../components/common/VoiceRecorderBar';
import { discardLocalRecording, uploadDmVoice } from '../../services/voiceNotes';
import { isDmVoicePath } from '../../utils/mediaUrl';
import { limitMessage, toUserMessage } from '../../utils/errors';
import { useFollowSystem } from '../../hooks/useFollowSystem';
import { useMatchSafety } from '../../components/match/MatchSafety';
import { getChatMeta, isAwaitingReplyError } from '../../services/matchChat';
import type { ChatMeta } from '../../services/matchChat';
import { getMatchPresence } from '../../services/matchPresence';
import { safeLaunchCamera } from '../../utils/safePicker';
import { pickPhotoFromLibrary } from '../../services/photoPicker';
import { checkMessage } from '../../utils/messageFilter';
import { blockUser } from '../../services/blocks';
import { ReportReasonSheet } from '../../components/report/ReportReasonSheet';
import { MessageActionSheet } from '../../components/chat/MessageActionSheet';
import { confirm, showAlert } from '../../utils/dialog';

// ─── Nav / Route types ───────────────────────────────────────────────────────

type ChatNav = NativeStackNavigationProp<DMStackParamList, 'DMChat'>;
type ChatRoute = RouteProp<DMStackParamList, 'DMChat'>;

// ─── Helpers ─────────────────────────────────────────────────────────────────

function formatTime(iso: string): string {
  const d = new Date(iso);
  const h = d.getHours().toString().padStart(2, '0');
  const m = d.getMinutes().toString().padStart(2, '0');
  return `${h}:${m}`;
}

// ─── Bubble component ────────────────────────────────────────────────────────

interface BubbleProps {
  message: DmMessageRow;
  isOwn: boolean;
  /** Reports THIS message (a photo the receiver finds inappropriate). */
  onReportPhoto?: () => void;
  /** Opens the fullscreen viewer for this photo (receives the stored dm-media path, never a signed URL). */
  onOpenPhoto?: (mediaPath: string) => void;
  /** Long press on the photo (the list's report/block sheet), since the photo's own Pressable would swallow it. */
  onLongPress?: () => void;
}

function MessageBubble({ message, isOwn, onReportPhoto, onOpenPhoto, onLongPress }: BubbleProps) {
  const c = useThemeColors();
  const { t } = useTranslation('social');
  const { t: tc } = useTranslation('common');
  // Photo moderation (migration 214), for the RECEIVER only — the sender always sees their own photo: while the verdict is
  // 'pending' or when it is 'blurred' the photo is blurred ("View anyway" / "Report"); 'rejected' is not shown at all.
  const [revealed, setRevealed] = useState(false);
  const moderation = message.media_moderation ?? null;
  const photoRejected = !isOwn && message.media_url != null && moderation === 'rejected';
  // 'pending' (no verdict yet): the receiver sees "Revisando foto…" over a blurred photo that opens as soon as it is approved; the sender sees
  // their own photo with an "En revisión" tag. 'blurred' keeps "Foto sensible" with "View anyway" / "Report".
  const photoPending = message.media_url != null && moderation === 'pending';
  const photoReviewing = !isOwn && photoPending;
  const photoBlurred = !isOwn && message.media_url != null && moderation === 'blurred' && !revealed;
  const photoGated = photoBlurred || photoReviewing;
  // Viewer rules: the sender always opens their own photo. The receiver opens it when it is clear (or has no verdict),
  // or 'blurred' AFTER tapping "View anyway". 'pending' never opens (even if revealed) and 'rejected' never opens.
  const canOpenPhoto =
    onOpenPhoto != null &&
    message.media_url != null &&
    (isOwn || moderation === null || moderation === 'clear' || (moderation === 'blurred' && revealed));

  // Bubble colors mirror chatThemes "default" style
  const bubbleOutBg = palette.brand;
  const bubbleOutText = palette.onBrand;
  const bubbleInBg = c.bgElevated;
  const bubbleInText = c.textPrimary;

  const bg = isOwn ? bubbleOutBg : bubbleInBg;
  const textColor = isOwn ? bubbleOutText : bubbleInText;

  // dm-media is private → resolve the stored path to a short-lived signed URL.
  // Legacy/demo values that already carry a scheme are returned as-is.
  const [mediaUri, setMediaUri] = useState<string | null>(null);
  const [mediaFailed, setMediaFailed] = useState(false);
  useEffect(() => {
    let alive = true;
    const raw = message.media_url;
    setMediaFailed(false);
    // A 'rejected' photo is NEVER requested by its receiver: since migration 217 the storage policy refuses to sign it for them.
    // (This also drops a URL signed earlier, when the verdict arrives while the chat is open.)
    if (raw == null || photoRejected) {
      setMediaUri(null);
      return;
    }
    // Lote H: only this conversation's dm-media (path or this project's Storage URL); anything else shows the placeholder, never loads.
    resolveDmMediaUrl(raw, { conversationId: message.conversation_id })
      .then((u) => { if (alive) setMediaUri(u); })
      .catch(() => { if (alive) { setMediaUri(null); setMediaFailed(true); } }); // e.g. hidden by a moderator: show a placeholder
    return () => { alive = false; };
  }, [message.media_url, message.conversation_id, photoRejected]);

  // A gift card replaces the bubble (the 🎁 body is just a fallback for older clients).
  if (message.gift_offer_id) return <GiftCard offerId={message.gift_offer_id} />;

  return (
    <View
      style={[
        styles.bubbleWrapper,
        isOwn ? styles.bubbleWrapperOut : styles.bubbleWrapperIn,
      ]}
    >
      <View
        style={[
          styles.bubble,
          { backgroundColor: bg },
          isOwn ? styles.bubbleOut : styles.bubbleIn,
        ]}
      >
        {/* Text body */}
        {message.body != null && message.body.length > 0 && (
          <Text style={[styles.bubbleText, { color: textColor }]}>
            {message.body}
          </Text>
        )}

        {/* Media image (signed URL resolved from the private dm-media bucket) */}
        {photoRejected ? (
          <View style={[styles.bubbleImage, styles.photoGate, { backgroundColor: c.bgBase }]}>
            <Text style={[styles.photoGateText, { color: c.textSecondary }]}>{tc('dmPhoto.rejected')}</Text>
            {onReportPhoto ? (
              <Pressable accessibilityRole="button" onPress={onReportPhoto} style={styles.photoGateBtn}>
                <Text style={[styles.photoGateBtnText, { color: c.textPrimary }]}>{tc('dmPhoto.report')}</Text>
              </Pressable>
            ) : null}
          </View>
        ) : mediaUri != null ? (
          <View>
            <Pressable
              disabled={!canOpenPhoto}
              onPress={() => { if (message.media_url) onOpenPhoto?.(message.media_url); }}
              onLongPress={onLongPress}
              delayLongPress={350}
              accessibilityRole={canOpenPhoto ? 'button' : undefined}
              accessibilityLabel={canOpenPhoto ? t('dmChat.openPhotoA11y') : undefined}
            >
              <Image
                source={{ uri: mediaUri }}
                accessibilityLabel={t('dmChat.photoA11y')}
                style={[styles.bubbleImage, photoGated && styles.bubbleImageGated]}
                resizeMode="cover"
                blurRadius={photoGated ? 40 : 0}
              />
            </Pressable>
            {isOwn && photoPending ? (
              <View pointerEvents="none" style={[styles.reviewTag, { backgroundColor: palette.scrimMedium }]}>
                <Text style={[styles.reviewTagText, { color: palette.onImageStrong }]}>{tc('dmPhoto.senderReviewing')}</Text>
              </View>
            ) : null}
            {photoReviewing ? (
              <View pointerEvents="none" style={[StyleSheet.absoluteFill, styles.photoGate, { backgroundColor: palette.scrim }]}>
                <Text style={[styles.photoGateTitle, { color: palette.onImageStrong }]}>{tc('dmPhoto.receiverReviewingTitle')}</Text>
                <Text style={[styles.photoGateText, { color: palette.onImageStrong }]}>{tc('dmPhoto.receiverReviewingHint')}</Text>
              </View>
            ) : null}
            {photoBlurred ? (
              <View style={[StyleSheet.absoluteFill, styles.photoGate, { backgroundColor: palette.scrim }]}>
                <Text style={[styles.photoGateTitle, { color: palette.onImageStrong }]}>{tc('dmPhoto.blurredTitle')}</Text>
                <Text style={[styles.photoGateText, { color: palette.onImageStrong }]}>{tc('dmPhoto.blurredHint')}</Text>
                <View style={styles.photoGateRow}>
                  <Pressable accessibilityRole="button" onPress={() => setRevealed(true)} style={styles.photoGateBtn}>
                    <Text style={[styles.photoGateBtnText, { color: palette.onImageStrong }]}>{tc('dmPhoto.showAnyway')}</Text>
                  </Pressable>
                  {onReportPhoto ? (
                    <Pressable accessibilityRole="button" onPress={onReportPhoto} style={styles.photoGateBtn}>
                      <Text style={[styles.photoGateBtnText, { color: palette.onImageStrong }]}>{tc('dmPhoto.report')}</Text>
                    </Pressable>
                  ) : null}
                </View>
              </View>
            ) : null}
          </View>
        ) : mediaFailed ? (
          <View style={[styles.bubbleImage, styles.photoGate, { backgroundColor: c.bgBase }]}>
            <Text style={[styles.photoGateText, { color: c.textSecondary }]}>{tc('dmPhoto.unavailable')}</Text>
          </View>
        ) : null}

        {/* Voice note (private dm-media bucket; voice_url holds the storage PATH) */}
        {message.voice_url != null && (
          <VoiceBubble
            id={message.id}
            source={
              isDmVoicePath(message.voice_url, message.conversation_id)
                ? { bucket: 'dm-media', path: message.voice_url }
                : null
            }
            durationSec={message.voice_duration_s}
            textColor={textColor}
          />
        )}

        {/* Meta row: time + read receipt (own messages only) */}
        <View
          style={[
            styles.bubbleMeta,
            isOwn ? styles.bubbleMetaOut : styles.bubbleMetaIn,
          ]}
        >
          <Text
            style={[
              styles.bubbleTime,
              { color: isOwn ? palette.onImageMuted : c.textTertiary },
            ]}
          >
            {formatTime(message.created_at)}
          </Text>

          {/* TODO(Task 1.13): respect read-receipts privacy setting before showing ticks */}
          {isOwn && (
            <View style={styles.readReceipt}>
              {message.read_at ? (
                // Double check = read
                <IconChecks size={14} color={palette.onImageStrong} strokeWidth={2} />
              ) : (
                // Single check = delivered/sent
                <IconCheck size={14} color={palette.onImageMuted} strokeWidth={2} />
              )}
            </View>
          )}
        </View>
      </View>
    </View>
  );
}

// ─── Screen ──────────────────────────────────────────────────────────────────

export default function DMChatScreen() {
  const c = useThemeColors();
  const { t } = useTranslation('social');
  const { t: tc } = useTranslation('common');
  const { t: tm } = useTranslation('match');
  const { t: tg } = useTranslation('chat');
  const insets = useSafeAreaInsets();
  // Same composer padding as the venue chat (ChatInput): safe-area aware when the keyboard is closed, 8 when open.
  const composerBottom = useComposerBottomPadding();
  const [androidKeyboardHeight, setAndroidKeyboardHeight] = useState(0);
  // Web only (0 on iOS / Android): how much of the page the on-screen keyboard covers, to lift the composer.
  const webKeyboardInset = useVisualViewportInset();
  useEffect(() => {
    if (Platform.OS !== 'android') return undefined;
    const show = Keyboard.addListener('keyboardDidShow', (e) => setAndroidKeyboardHeight(Math.max(0, Dimensions.get('screen').height - e.endCoordinates.screenY)));
    const hide = Keyboard.addListener('keyboardDidHide', () => setAndroidKeyboardHeight(0));
    return () => { show.remove(); hide.remove(); };
  }, []);
  const navigation = useNavigation<ChatNav>();
  const route = useRoute<ChatRoute>();
  const { user } = useAuth();

  const { conversationId } = route.params;

  const [messages, setMessages] = useState<DmMessageRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [text, setText] = useState(route.params.prefill ?? '');
  // Web only (native: nothing): the box starts one line tall (styles.textInput: padding 9 + line 20 + borders) and grows to maxHeight.
  const composerRef = useRef<TextInput>(null);
  const composerFit = useComposerFit(composerRef, text, {
    minHeight: 2 * 9 + 20 + 2 * StyleSheet.hairlineWidth,
    maxHeight: 120,
    lineHeight: 20,
    borderWidth: StyleSheet.hairlineWidth,
  });
  const [sending, setSending] = useState(false);
  // Path of the photo currently open in the fullscreen viewer (closed if a moderator hides that message).
  const viewerPathRef = useRef<string | null>(null);

  // ── Ephemeral Match chat (Fase D5) ───────────────────────────────────────────
  const [meta, setMeta] = useState<ChatMeta | null>(null);
  const loadMeta = useCallback(async () => {
    if (!user) return;
    setMeta(await getChatMeta(conversationId, user.id));
  }, [conversationId, user]);

  useEffect(() => {
    void loadMeta();
  }, [loadMeta]);

  const isEphemeral = meta?.ephemeralBusinessId != null;

  // 🎁: only while both of us are present at my current venue (server verdict, re-asked on focus).
  const [giftTick, setGiftTick] = useState(0);
  useFocusEffect(useCallback(() => setGiftTick((n) => n + 1), []));
  const { available: giftAvailable, businessId: giftBusinessId } = useGiftAvailable(meta?.otherUserId, giftTick);
  const [giftOpen, setGiftOpen] = useState(false);
  // Real follow state with the other person; a mutual follow makes the chat permanent server-side.
  const follow = useFollowSystem(isEphemeral ? meta?.otherUserId : null);
  useEffect(() => {
    if (isEphemeral && !follow.loading) void loadMeta(); // relation changed → ephemeral flag may be gone
  }, [follow.relation, follow.loading, isEphemeral, loadMeta]);

  const safety = useMatchSafety({
    businessId: meta?.ephemeralBusinessId ?? '',
    roomId: getMatchPresence().roomId,
    targetUserId: meta?.otherUserId ?? null,
    targetName: meta?.otherName ?? '',
    onBlocked: () => navigation.goBack(),
  });

  // Report / block: long-press a received message, or the ⋯ menu of a normal chat (Match chats keep their own menu).
  const [msgAction, setMsgAction] = useState<DmMessageRow | null>(null);
  const [reportTarget, setReportTarget] = useState<{ type: 'user' | 'dm_message'; id: string } | null>(null);
  const [reportVisible, setReportVisible] = useState(false);
  const otherName = meta?.otherName ?? t('dmChat.title');

  const startReport = useCallback((type: 'user' | 'dm_message', id: string) => {
    setMsgAction(null);
    setReportTarget({ type, id });
    setTimeout(() => setReportVisible(true), 350); // after the closing sheet is gone (two modals on iOS)
  }, []);

  const confirmBlockOther = useCallback(() => {
    const otherId = meta?.otherUserId;
    setMsgAction(null);
    if (!otherId) return;
    void confirm(tc('report.blockTitle', { name: otherName }), tc('report.blockMessage'), { confirmText: tc('report.blockConfirm'), cancelText: tc('actions.cancel'), destructive: true }).then((accepted) => {
      if (!accepted) return;
      void blockUser(otherId)
        .then(() => navigation.goBack())
        .catch(() => showAlert(tc('state.error'), tc('report.blockError')));
    });
  }, [meta?.otherUserId, otherName, navigation, tc]);

  const openUserMenu = useCallback(() => {
    const otherId = meta?.otherUserId;
    if (!otherId) return;
    showAlert(otherName, undefined, [
      { text: tc('report.reportUser'), onPress: () => startReport('user', otherId) },
      { text: tc('report.block', { name: otherName }), style: 'destructive', onPress: confirmBlockOther },
      { text: tc('actions.cancel'), style: 'cancel' },
    ]);
  }, [meta?.otherUserId, otherName, startReport, confirmBlockOther, tc]);

  // The first sender must wait for a reply (server rule); I'm waiting when I sent the first message.
  const waitingForReply = isEphemeral && meta?.awaitingReply === true && meta?.firstSenderId === user?.id;

  // ── Fetch messages ──────────────────────────────────────────────────────────

  const fetchMessages = useCallback(async () => {
    if (!user) return;
    try {
      const data = await listMessages(conversationId, user.id);
      // listMessages returns newest-first; FlatList is inverted so this is correct
      setMessages(data);
    } catch (err) {
      console.warn('[DMChat] fetch error', err);
    }
  }, [conversationId, user]);

  // ── Initial load + markRead ─────────────────────────────────────────────────

  useEffect(() => {
    if (!user) return;

    fetchMessages().finally(() => setLoading(false));

    // Mark received messages as read when the screen opens
    markRead(conversationId, user.id).catch((err) =>
      console.warn('[DMChat] markRead error', err),
    );
  }, [conversationId, user, fetchMessages]);

  const resyncRetryRef = useRef<{ timer: ReturnType<typeof setTimeout> | null; failures: number }>({ timer: null, failures: 0 });

  // ── Catch-up after a Realtime gap ───────────────────────────────────────────

  // Same fetch as the first load (hidden-conversation cut included), merged into the thread without duplicates.
  // listMessages returns the WHOLE thread (a superset of "the last 50", no created_at filter, nothing depends on the
  // device clock), so a catch-up can never leave a hole in the history. Retries: each request times out by itself
  // (services/fetchWithTimeout), so a dead connection after a network change cannot hang it.
  const resyncMessages = useCallback(async () => {
    if (!user) return;
    if (resyncRetryRef.current.timer) clearTimeout(resyncRetryRef.current.timer);
    resyncRetryRef.current.timer = null;
    try {
      const data = await retryWithTimeout(() => listMessages(conversationId, user.id), { attempts: 3, delayMs: 1_500 });
      setMessages((prev) => mergeMessages(prev, data));
      resyncRetryRef.current.failures = 0;
    } catch (err) {
      console.warn('[DMChat] resync error', err);
      // The network may still be settling (requests can stall for a while after it comes back): try again later.
      const retry = resyncRetryRef.current;
      if (retry.failures < 8) {
        retry.failures += 1;
        retry.timer = setTimeout(() => {
          retry.timer = null;
          void resyncMessages();
        }, 15_000);
      }
    }
  }, [conversationId, user]);

  // A pending "try again later" must not outlive the screen.
  useEffect(() => () => {
    if (resyncRetryRef.current.timer) clearTimeout(resyncRetryRef.current.timer);
  }, []);

  // ── Realtime subscription ────────────────────────────────────────────────────

  // The channel recovers by itself (backoff + catch-up); "Reconectando…" shows if it stays down > 3 s.
  const meId = user?.id ?? '';
  const { reconnecting: channelReconnecting } = useResilientChannel({
    enabled: isSupabaseConfigured && !!user,
    name: `dm_chat_${conversationId}`,
    scopeKey: `${conversationId}:${meId}`,
    configure: (channel) =>
      channel
        .on(
          'postgres_changes',
          {
            event: 'INSERT',
            schema: 'public',
            table: 'dm_messages',
            filter: `conversation_id=eq.${conversationId}`,
          },
          (payload) => {
            const newMsg = payload.new as DmMessageRow;
            // Dedupe: a catch-up after a Realtime gap may already have brought this row.
            setMessages((prev) => (prev.some((m) => m.id === newMsg.id) ? prev : [newMsg, ...prev]));
            // Their reply frees me; my first message puts me in "waiting" (ephemeral chats only).
            setMeta((m) => {
              if (!m || m.ephemeralBusinessId == null) return m;
              if (newMsg.sender_id !== meId) return { ...m, awaitingReply: false };
              return m.firstSenderId == null ? { ...m, firstSenderId: meId, awaitingReply: true } : m;
            });

            // If the message is from the other user, mark it read immediately
            if (newMsg.sender_id !== meId) {
              markRead(conversationId, meId).catch(() => {});
            }
          },
        )
          .on(
          'postgres_changes',
          {
            event: 'UPDATE',
            schema: 'public',
            table: 'dm_messages',
            filter: `conversation_id=eq.${conversationId}`,
          },
          (payload) => {
            // A moderator hid a message of the other person (migration 213): it disappears from the thread at once.
            const row = payload.new as { id?: string; sender_id?: string; hidden_at?: string | null; media_url?: string | null; media_moderation?: DmMessageRow['media_moderation'] };
            if (row.hidden_at && row.id && row.sender_id !== meId) {
              setMessages((prev) => prev.filter((m) => m.id !== row.id));
              // The photo being viewed was just hidden: close the viewer instead of leaving it on screen.
              if (row.media_url && viewerPathRef.current === row.media_url) setViewerUri(null);
            } else if (row.id && row.media_moderation !== undefined) {
              // The photo verdict arrived (migration 214): update the bubble in place (blur on / off, rejected). An event that does
              // not carry the column (a read receipt, say) must not erase a verdict that is already known.
              setMessages((prev) => prev.map((m) => (m.id === row.id ? { ...m, media_moderation: row.media_moderation ?? null } : m)));
            }
          },
        ),
    onResubscribed: () => {
      void resyncMessages();
    },
  });

  // ── Send text ───────────────────────────────────────────────────────────────

  const handleSendText = useCallback(async () => {
    if (!user || text.trim().length === 0 || sending) return;
    const body = text.trim();
    if (!checkMessage(body).allowed) {
      showAlert(tc('contentFilter.title'), tc('contentFilter.blocked'));
      return; // the text stays in the box
    }
    setText('');
    setSending(true);
    try {
      await sendMessage({ conversationId, senderId: user.id, body });
    } catch (err) {
      console.warn('[DMChat] send error', err);
      if (isAwaitingReplyError(err)) {
        setMeta((m) => (m ? { ...m, firstSenderId: user.id, awaitingReply: true } : m));
        showAlert(t('dmChat.errorTitle'), tm('chat.waitingBody'));
      } else {
        showAlert(t('dmChat.errorTitle'), limitMessage(err) ?? t('dmChat.sendTextError'));
      }
      setText(body); // restore on failure
    } finally {
      setSending(false);
    }
  }, [user, text, sending, conversationId, t, tm, tc]);

  // ── Pick & send photo ───────────────────────────────────────────────────────

  // Camera and gallery end in the same send. safeLaunch* already applies normalizeImageUri.
  const sendPickedPhoto = useCallback(
    async (result: ImagePicker.ImagePickerResult | null) => {
      if (!user || !result || result.canceled || result.assets.length === 0) return;
      const asset = result.assets[0];
      // dm-media does not accept GIFs (and SafeSearch only looks at an animated GIF's first frame): never upload one.
      if (asset.mimeType?.toLowerCase() === 'image/gif' || /\.gif(\?|$)/i.test(asset.fileName ?? asset.uri)) {
        showAlert(t('dmChat.gifNotAllowedTitle'), t('dmChat.gifNotAllowed'));
        return;
      }
      // Upload to the PRIVATE dm-media bucket; store the returned path in media_url
      // (resolved to a signed URL on render). Path: {conversationId}/{uid}/{ts}_{rand}.jpg
      try {
        const path = await uploadDmPhoto(conversationId, user.id, asset.uri, asset.mimeType);
        await sendMessage({
          conversationId,
          senderId: user.id,
          mediaUrl: path,
        });
      } catch (err) {
        console.warn('[DMChat] photo send error', err);
        showAlert(t('dmChat.errorTitle'), limitMessage(err) ?? t('dmChat.sendPhotoError'));
      }
    },
    [user, conversationId, t],
  );

  const pickFromGallery = useCallback(async () => {
    // No library permission (services/photoPicker.ts). legacy:true — classic Android picker (see AttachmentPanel).
    const result = await pickPhotoFromLibrary({
      // quality 1: the picker does not compress; the only compression is normalizeImageUri (2000 px, JPEG 0.85).
      quality: 1,
      legacy: true,
    });
    await sendPickedPhoto(result);
  }, [sendPickedPhoto]);

  const takePhoto = useCallback(async () => {
    const permission = await ImagePicker.requestCameraPermissionsAsync();
    if (!permission.granted) {
      showAlert(
        tg('input.cameraPermissionTitle'),
        tg('input.cameraPermissionMessage'),
      );
      return;
    }
    const result = await safeLaunchCamera({
      mediaTypes: ['images'],
      allowsEditing: true,
      quality: 1, // see pickFromGallery: normalizeImageUri is the only compression
    });
    await sendPickedPhoto(result);
  }, [tg, sendPickedPhoto]);

  // ── Fullscreen photo viewer ─────────────────────────────────────────────────
  // Signed URLs expire (1 h), so a NEW one is requested every time the viewer opens. It is the ORIGINAL object in dm-media
  // (no transform, no thumbnail). Prefetching first lets us show a translated error instead of an empty black screen.
  const [viewerUri, setViewerUri] = useState<string | null>(null);
  const openingPhotoRef = useRef(false);
  const openPhoto = useCallback(
    async (mediaPath: string) => {
      if (openingPhotoRef.current) return;
      openingPhotoRef.current = true;
      try {
        const url = await resolveDmMediaUrl(mediaPath, { conversationId });
        if (!/^file:/i.test(url)) await Image.prefetch(url);
        viewerPathRef.current = mediaPath;
        setViewerUri(url);
      } catch (err) {
        console.warn('[DMChat] photo viewer load error', err);
        showAlert(t('dmChat.photoViewerErrorTitle'), t('dmChat.photoViewerError'));
      } finally {
        openingPhotoRef.current = false;
      }
    },
    [t],
  );

  // Photo button: Take photo / Choose from gallery / Cancel (same idea as ChatInput.handleCameraPress).
  const handlePickPhoto = useCallback(() => {
    if (!user) return;
    const labels = {
      camera: t('dmChat.takePhoto'),
      gallery: t('dmChat.chooseFromGallery'),
      cancel: tc('actions.cancel'),
    };
    if (Platform.OS === 'ios') {
      ActionSheetIOS.showActionSheetWithOptions(
        {
          title: t('dmChat.photoSourceTitle'),
          options: [labels.camera, labels.gallery, labels.cancel],
          cancelButtonIndex: 2,
        },
        (index) => {
          if (index === 0) void takePhoto();
          else if (index === 1) void pickFromGallery();
        },
      );
      return;
    }
    showAlert(t('dmChat.photoSourceTitle'), undefined, [
      { text: labels.camera, onPress: () => void takePhoto() },
      { text: labels.gallery, onPress: () => void pickFromGallery() },
      { text: labels.cancel, style: 'cancel' },
    ]);
  }, [user, t, tc, takePhoto, pickFromGallery]);

  // ── Voice note ──────────────────────────────────────────────────────────────

  const [recordingVoice, setRecordingVoice] = useState(false);

  const handleVoiceSend = useCallback(
    async (recording: VoiceRecording) => {
      setRecordingVoice(false);
      if (!user) {
        void discardLocalRecording(recording.uri);
        return;
      }
      try {
        // Upload to the PRIVATE dm-media bucket; store the PATH (never file://) in voice_url.
        const path = await uploadDmVoice(conversationId, user.id, recording.uri);
        await sendMessage({
          conversationId,
          senderId: user.id,
          voiceUrl: path,
          voiceDurationSeconds: recording.durationSec,
        });
      } catch (err) {
        console.warn('[DMChat] voice send error', err);
        showAlert(t('dmChat.errorTitle'), toUserMessage(err, 'errors:app.VOICE_UPLOAD_FAILED'));
      } finally {
        void discardLocalRecording(recording.uri);
      }
    },
    [user, conversationId, t],
  );
  const handleVoiceCancel = useCallback(() => setRecordingVoice(false), []);

  // ── Render ──────────────────────────────────────────────────────────────────

  return (
    <KeyboardAvoidingView
      style={[styles.container, { backgroundColor: c.bgBase, paddingBottom: androidKeyboardHeight + webKeyboardInset }]}
      // Web has no keyboard events: useVisualViewportInset lifts the composer instead (0 on iOS / Android).
      enabled={Platform.OS !== 'web'}
      // iOS: KeyboardAvoidingView. Android: the window is not resized (edge-to-edge) and KeyboardAvoidingView's
      // 'height' mode over-corrected and left a grey strip once the keyboard closed, so the keyboard height is
      // applied as bottom padding instead (androidKeyboardHeight).
      behavior={Platform.OS === 'ios' ? 'padding' : undefined}
      // 0: this KeyboardAvoidingView is the screen root, so there is nothing above it to offset. A non-zero offset
      // (it was insets.bottom) lifted the composer that much above the keys, leaving a gap.
      keyboardVerticalOffset={0}
    >
      {/* Header */}
      <View
        style={[
          styles.header,
          {
            backgroundColor: c.bgSurface,
            borderBottomColor: c.borderSubtle,
            paddingTop: insets.top + 8,
          },
        ]}
      >
        <TouchableOpacity
          testID="dm-back"
          style={styles.backButton}
          onPress={() => navigation.goBack()}
          accessibilityRole="button"
          accessibilityLabel={tc('back')}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
        >
          <IconArrowLeft size={24} color={c.textPrimary} strokeWidth={2} />
        </TouchableOpacity>
        <Text style={[styles.headerTitle, { color: c.textPrimary }]} numberOfLines={1}>
          {meta?.otherName ?? t('dmChat.title')}
        </Text>
        {giftAvailable && giftBusinessId && meta?.otherUserId ? (
          <Pressable
            testID="dm-gift-button"
            onPress={() => setGiftOpen(true)}
            accessibilityRole="button"
            accessibilityLabel={tg('gift.buttonA11y', { name: meta.otherName ?? '' })}
            style={styles.giftBtn}
          >
            <IconGift size={22} color={palette.brand} strokeWidth={2} />
          </Pressable>
        ) : null}
        {!isEphemeral && meta?.otherUserId ? (
          <Pressable
            testID="dm-menu"
            onPress={openUserMenu}
            accessibilityRole="button"
            accessibilityLabel={tc('report.reportUser')}
            hitSlop={10}
            style={styles.moreBtn}
          >
            <IconDots size={22} color={c.textPrimary} />
          </Pressable>
        ) : null}
        {isEphemeral && (
          <>
            <Pressable
              onPress={() => void follow.follow()}
              disabled={follow.relation !== 'none' || follow.busy || follow.loading}
              accessibilityRole="button"
              style={[styles.followBtn, { borderColor: palette.brand, backgroundColor: follow.relation === 'none' ? palette.brandFill : 'transparent' }]}
            >
              <Text style={[styles.followBtnText, { color: follow.relation === 'none' ? palette.onBrand : palette.brand }]}>
                {follow.relation === 'following'
                  ? tm('chat.following')
                  : follow.relation === 'requested'
                    ? tm('chat.requested')
                    : tm('chat.follow')}
              </Text>
            </Pressable>
            <Pressable
              onPress={safety.openMenu}
              accessibilityRole="button"
              accessibilityLabel={tm('safety.menuTitle')}
              hitSlop={10}
              style={styles.moreBtn}
            >
              <IconDots size={22} color={c.textPrimary} />
            </Pressable>
          </>
        )}
      </View>

      <ReconnectingBanner
        visible={channelReconnecting}
        textColor={c.textSecondary}
        backgroundColor={c.bgElevated}
        borderColor={c.borderSubtle}
      />

      {/* Permanent banner while the chat only exists inside the venue */}
      {isEphemeral && (
        <View style={[styles.ephemeralBanner, { backgroundColor: c.bgElevated, borderBottomColor: c.borderSubtle }]}>
          <Text style={[styles.ephemeralBannerText, { color: c.textSecondary }]}>
            {tm('chat.banner', { business: meta?.businessName ?? '' })}
          </Text>
        </View>
      )}

      {/* Messages */}
      {loading ? (
        <View style={styles.center}>
          <Spinner color={palette.brand} />
        </View>
      ) : (
        <FlatList
          data={messages}
          keyExtractor={(item) => item.id}
          keyboardShouldPersistTaps="handled"
          inverted
          renderItem={({ item }) => (
            <Pressable
              accessible={false}
              delayLongPress={350}
              disabled={item.sender_id === user?.id}
              onLongPress={() => setMsgAction(item)}
            >
              <MessageBubble
                message={item}
                isOwn={item.sender_id === user?.id}
                onReportPhoto={() => startReport('dm_message', item.id)}
                onOpenPhoto={openPhoto}
                onLongPress={item.sender_id === user?.id ? undefined : () => setMsgAction(item)}
              />
            </Pressable>
          )}
          contentContainerStyle={styles.messageList}
          ListEmptyComponent={
            <View style={styles.emptyCenter}>
              <Text style={[styles.emptyText, { color: c.textTertiary }]}>
                {t('dmChat.sayHello')}
              </Text>
            </View>
          }
        />
      )}

      {/* Composer — replaced by the voice recorder while recording */}
      {recordingVoice ? (
        <View style={{ paddingBottom: composerBottom - 8, backgroundColor: c.bgSurface }}>
          <VoiceRecorderBar
            onSend={(rec) => void handleVoiceSend(rec)}
            onCancel={handleVoiceCancel}
            textColor={c.textPrimary}
            accentColor={palette.brand}
            backgroundColor={c.bgSurface}
            borderColor={c.borderSubtle}
          />
        </View>
      ) : (
      <>
      {!canRecordVoice() ? (
        <Text style={{ fontSize: 12, textAlign: 'center', paddingTop: 6, color: c.textTertiary, backgroundColor: c.bgSurface }}>
          {tc('voice.webUnsupported')}
        </Text>
      ) : null}
      <View
        style={[
          styles.composer,
          {
            backgroundColor: c.bgSurface,
            borderTopColor: c.borderSubtle,
            paddingBottom: composerBottom,
          },
        ]}
      >
        {/* Photo picker */}
        <TouchableOpacity
          testID="dm-photo"
          accessibilityRole="button"
          accessibilityLabel={t('dmChat.sendPhotoA11y')}
          style={styles.composerIconBtn}
          onPress={handlePickPhoto}
          disabled={waitingForReply}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
        >
          <IconPhoto size={22} color={c.textSecondary} strokeWidth={2} />
        </TouchableOpacity>

        {/* Voice note (hidden on web browsers that cannot record MP4) */}
        {canRecordVoice() ? (
        <TouchableOpacity
          style={styles.composerIconBtn}
          onPress={() => setRecordingVoice(true)}
          disabled={waitingForReply}
          accessibilityRole="button"
          accessibilityLabel={tc('voice.record')}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
        >
          <IconMicrophone size={22} color={c.textSecondary} strokeWidth={2} />
        </TouchableOpacity>
        ) : null}

        {/* Text input */}
        <TextInput
          ref={composerRef}
          style={[
            styles.textInput,
            {
              backgroundColor: c.bgElevated,
              color: c.textPrimary,
              borderColor: c.borderSubtle,
            },
            composerFit.style,
          ]}
          {...composerFit.inputProps}
          placeholder={waitingForReply ? tm('chat.waitingPlaceholder') : t('dmChat.placeholder')}
          placeholderTextColor={c.textTertiary}
          editable={!waitingForReply}
          value={text}
          onChangeText={setText}
          multiline
          maxLength={2000}
          returnKeyType="default"
        />

        {/* Send button */}
        <TouchableOpacity
          style={[
            styles.sendBtn,
            {
              backgroundColor:
                text.trim().length > 0 ? palette.brand : c.bgElevated,
              opacity: sending ? 0.6 : 1,
            },
          ]}
          testID="dm-send"
          accessibilityRole="button"
          accessibilityLabel={tc('sendMessage')}
          onPress={handleSendText}
          disabled={text.trim().length === 0 || sending || waitingForReply}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
        >
          <IconSend
            size={18}
            color={text.trim().length > 0 ? palette.onBrand : c.textTertiary}
            strokeWidth={2}
          />
        </TouchableOpacity>
      </View>
      </>
      )}
      {safety.sheets}
      <MessageActionSheet
        visible={msgAction !== null}
        authorName={otherName}
        onReport={() => { if (msgAction) startReport('dm_message', msgAction.id); }}
        onBlock={confirmBlockOther}
        onClose={() => setMsgAction(null)}
      />
      {/* Fullscreen photo viewer: pinch 1x–4x, double tap, tap outside / swipe down / X to close */}
      <ImageViewerModal
        visible={viewerUri != null}
        uri={viewerUri}
        onClose={() => { viewerPathRef.current = null; setViewerUri(null); }}
      />
      <ReportReasonSheet
        visible={reportVisible}
        targetName={otherName}
        contentType={reportTarget?.type ?? 'user'}
        contentId={reportTarget?.id ?? ''}
        onClose={() => setReportVisible(false)}
      />
      {giftBusinessId && meta?.otherUserId ? (
        <GiftSheet
          visible={giftOpen}
          onClose={() => setGiftOpen(false)}
          businessId={giftBusinessId}
          venueName={meta?.businessName ?? ''}
          recipient={{ id: meta.otherUserId, name: meta.otherName ?? '' }}
          conversationId={conversationId}
          onSent={() => {
            setGiftOpen(false);
            showAlert(tg('gift.sentTitle'), tg('gift.sentBody'));
          }}
        />
      ) : null}
    </KeyboardAvoidingView>
  );
}

// ─── Styles ──────────────────────────────────────────────────────────────────

const styles = StyleSheet.create({
  container: {
    flex: 1,
  },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingBottom: 12,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  backButton: {
    marginRight: 12,
  },
  followBtn: {
    minHeight: 36,
    paddingHorizontal: 12,
    borderRadius: 18,
    borderWidth: 1,
    alignItems: 'center',
    justifyContent: 'center',
    marginRight: 4,
  },
  followBtnText: { fontSize: 13, fontWeight: '700' },
  moreBtn: { minWidth: 44, minHeight: 44, alignItems: 'center', justifyContent: 'center' },
  ephemeralBanner: { paddingHorizontal: 16, paddingVertical: 8, borderBottomWidth: StyleSheet.hairlineWidth },
  ephemeralBannerText: { fontSize: 12, lineHeight: 17, textAlign: 'center' },
  giftBtn: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center' },
  headerTitle: {
    fontSize: 17,
    fontWeight: '600',
    flex: 1,
  },
  center: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
  messageList: {
    paddingHorizontal: 12,
    paddingVertical: 8,
  },
  emptyCenter: {
    // inverted list so "empty" shows at bottom; padding compensates
    paddingTop: 200,
    alignItems: 'center',
  },
  emptyText: {
    fontSize: 15,
  },

  // Bubbles
  bubbleWrapper: {
    marginVertical: 3,
    maxWidth: '80%',
  },
  bubbleWrapperOut: {
    alignSelf: 'flex-end',
  },
  bubbleWrapperIn: {
    alignSelf: 'flex-start',
  },
  bubble: {
    borderRadius: 18,
    paddingHorizontal: 14,
    paddingVertical: 8,
  },
  bubbleOut: {
    borderBottomRightRadius: 4,
  },
  bubbleIn: {
    borderBottomLeftRadius: 4,
  },
  bubbleText: {
    fontSize: 15,
    lineHeight: 21,
  },
  photoGate: { alignItems: 'center', justifyContent: 'center', gap: 6, padding: 12 },
  photoGateTitle: { fontSize: 15, fontWeight: '800', textAlign: 'center' },
  photoGateText: { fontSize: 12, lineHeight: 16, textAlign: 'center' },
  // The two actions are stacked: side by side they did not fit the 200 px photo and "Reportar" was cut off. The
  // gated photo is taller (bubbleImageGated) so title + hint + both 40 px actions fit whole.
  photoGateRow: { flexDirection: 'column', alignItems: 'center', gap: 0, marginTop: 2 },
  photoGateBtn: { minHeight: 40, paddingHorizontal: 12, alignItems: 'center', justifyContent: 'center' },
  photoGateBtnText: { fontSize: 13, fontWeight: '700', textDecorationLine: 'underline' },
  bubbleImageGated: { height: 200 },
  reviewTag: { position: 'absolute', left: 8, bottom: 8, paddingHorizontal: 8, paddingVertical: 3, borderRadius: 999 },
  reviewTagText: { fontSize: 11, fontWeight: '700' },
  bubbleImage: {
    width: 200,
    height: 160,
    borderRadius: 12,
    marginVertical: 4,
  },
  bubbleMeta: {
    flexDirection: 'row',
    alignItems: 'center',
    marginTop: 3,
  },
  bubbleMetaOut: {
    justifyContent: 'flex-end',
  },
  bubbleMetaIn: {
    justifyContent: 'flex-start',
  },
  bubbleTime: {
    fontSize: 11,
  },
  readReceipt: {
    marginLeft: 4,
  },

  // Composer
  composer: {
    flexDirection: 'row',
    alignItems: 'flex-end',
    paddingHorizontal: 12,
    paddingTop: 8,
    borderTopWidth: StyleSheet.hairlineWidth,
    gap: 8,
  },
  // 44 x 44 pt touch target (the icon is 22).
  composerIconBtn: {
    width: 44,
    height: 44,
    alignItems: 'center',
    justifyContent: 'center',
  },
  textInput: {
    flex: 1,
    borderRadius: 20,
    borderWidth: StyleSheet.hairlineWidth,
    paddingHorizontal: 14,
    paddingTop: 9,
    paddingBottom: 9,
    fontSize: 15,
    maxHeight: 120,
    lineHeight: 20,
  },
  // 44 x 44 pt touch target, drawn as a 36 pt circle (hitSlop of 4 on the button makes up the rest).
  sendBtn: {
    width: 36,
    height: 36,
    borderRadius: 18,
    alignItems: 'center',
    justifyContent: 'center',
    marginBottom: 4,
  },
});
