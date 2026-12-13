/**
 * JChat 3.0 — ChatTopBar (Task 2.4)
 *
 * The header area of a chat room:
 *   [Back] [Business icon + name · N people here]   [💬 dot] [🔔 badge] [🍴 menu — only if menu_enabled] [⋯]
 *
 * Layout below the top bar:
 *   - SubRoomTabs (horizontal scroll of sub-rooms)
 *   - User avatars row (horizontal scroll of users currently in the room)
 *
 * The menu icon has a left divider and is only rendered when
 * `business.menu_enabled === true`.
 *
 * Props:
 *   business       — business data (name, icon_emoji, menu_enabled)
 *   activeCount    — number of users currently in the room
 *   theme          — active ChatTheme
 *   usersInRoom    — list of user summaries for the avatar row
 *   onBack         — called when the back button is pressed
 *   onMenuPress    — called when the menu icon is pressed
 *   onUserPress    — called when an avatar in the row is tapped (opens quick card)
 *   children       — SubRoomTabs (rendered between top bar and avatar row)
 */

import React, { useCallback, useRef } from 'react';
import {
  Image,
  type LayoutChangeEvent,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import {
  IconArrowLeft,
  IconBell,
  IconDots,
  IconLayoutGrid,
  IconMessageCircle,
  IconToolsKitchen2,
  IconUser,
} from '@tabler/icons-react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import type { ChatTheme } from '../../theme/chatThemes';
import { webSlop } from '../../utils/touchTarget';
import { palette } from '../../theme/tokens';
import type { UserAnchor } from './MessageBubble';
import { getInitials } from '../../utils/initials';
import { BusinessIcon } from '../common/BusinessIcon';
import { tableSections } from '../../utils/tableRoomPeople';
import { useKeyboardOpen } from '../../hooks/useKeyboardOpen';
import { typeCap, typeStyle } from '../../theme/typography';

// ── Types ──────────────────────────────────────────────────────────────────────

export interface BusinessSummary {
  id: string;
  name: string;
  icon_emoji: string | null;
  /** The icon image the owner uploaded; shown instead of the emoji when it exists and loads. */
  icon_url?: string | null;
  menu_enabled: boolean;
}

export interface UserSummary {
  id: string;
  display_name: string;
  avatar_url: string | null;
  /** Migration 299, in a table's subchat: at this table, or just looking at its chat. */
  relation?: 'anchored' | 'visiting' | 'present';
  /** True when the user entered the room as incognito */
  is_incognito?: boolean;
  /** Nickname to show when incognito */
  nickname?: string;
}

export interface ChatTopBarProps {
  business: BusinessSummary;
  activeCount: number;
  theme: ChatTheme;
  usersInRoom: UserSummary[];
  onBack: () => void;
  onMenuPress: () => void;
  /** Opens the Messages (DM inbox) on top of the chat. The 💬 button only shows when provided. */
  onMessagesPress?: () => void;
  /** Red dot (no number) on the 💬 button while there are unread DMs. */
  hasUnreadDms?: boolean;
  /** Opens the 🔔 notifications sheet. */
  onBellPress?: () => void;
  /** Unread notifications (badge on the bell). */
  unreadCount?: number;
  /** Opens the ⋯ options sheet. The button only shows when provided. */
  onMorePress?: () => void;
  /** Ref of the ⋯ button (the first-time profile hint points at it). */
  moreButtonRef?: React.Ref<View>;
  onUserPress: (userId: string, displayName: string, anchor: UserAnchor) => void;
  /** Opens / closes the "Personas en el local" gallery. The grid button at the end of the row of photos only shows when provided. */
  onGalleryPress?: () => void;
  galleryOpen?: boolean;
  /** The bar's own layout (the gallery panel starts at its bottom edge). */
  onLayout?: (event: LayoutChangeEvent) => void;
  children?: React.ReactNode;
}

// ── Compact user avatar ────────────────────────────────────────────────────────

interface UserAvatarProps {
  user: UserSummary;
  theme: ChatTheme;
  onPressUser: (userId: string, displayName: string, anchor: UserAnchor) => void;
}

function UserAvatar({ user, theme, onPressUser }: UserAvatarProps) {
  const { t } = useTranslation('chat');
  const displayName =
    user.is_incognito && user.nickname ? user.nickname : user.display_name;
  const ref = useRef<View>(null);

  // Tap → measure the avatar rect (window coords) and open the anchored quick card.
  const handlePress = useCallback(() => {
    if (user.is_incognito) return; // never open the real profile of an incognito user
    const node = ref.current;
    if (node && typeof node.measureInWindow === 'function') {
      node.measureInWindow((x, y, width, height) => {
        onPressUser(user.id, displayName, { x, y, width, height });
      });
    } else {
      onPressUser(user.id, displayName, { x: 0, y: 0, width: 0, height: 0 });
    }
  }, [onPressUser, user.id, user.is_incognito, displayName]);

  return (
    <Pressable
      ref={ref}
      testID={`chat-person-${user.id}`}
      onPress={handlePress}
      accessibilityRole="button"
      accessibilityLabel={t('topBar.userTapA11y', { name: displayName })}
      // 40 pt avatar + 2 pt slop on every side = 44 pt touch area.
      hitSlop={2}
      style={[avatarStyles.wrap, webSlop(2), Platform.OS === 'web' ? { marginHorizontal: 1 } : null]}
    >
      {!user.is_incognito && user.avatar_url ? (
        <Image
          source={{ uri: user.avatar_url }}
          style={[avatarStyles.img, { borderColor: theme.border }]}
        />
      ) : (
        <View style={[avatarStyles.img, avatarStyles.fallback, { backgroundColor: theme.bubbleInBg, borderColor: theme.border }]}>
          <Text maxFontSizeMultiplier={typeCap('compact')} style={[avatarStyles.initial, { color: theme.bubbleInText }]}>
            {getInitials(displayName)}
          </Text>
        </View>
      )}
    </Pressable>
  );
}

const avatarStyles = StyleSheet.create({
  wrap: {
    marginHorizontal: 3,
  },
  img: {
    width: 40,
    height: 40,
    borderRadius: 20,
    borderWidth: 1.5,
  },
  fallback: {
    alignItems: 'center',
    justifyContent: 'center',
  },
  initial: {
    ...typeStyle('compact'),
    fontWeight: '700',
  },
});

// ── Main component ─────────────────────────────────────────────────────────────

export function ChatTopBar({
  business,
  activeCount,
  theme,
  usersInRoom,
  onBack,
  onMenuPress,
  onMessagesPress,
  hasUnreadDms = false,
  onBellPress,
  unreadCount = 0,
  onMorePress,
  moreButtonRef,
  onUserPress,
  onGalleryPress,
  galleryOpen = false,
  onLayout,
  children,
}: ChatTopBarProps) {
  const { t } = useTranslation('chat');
  const insets = useSafeAreaInsets();
  // With the keyboard up the avatar strip steps aside: the message list keeps the room (large fonts left it a sliver).
  const keyboardOpen = useKeyboardOpen();
  // A table's subchat: two groups with their title and number. Null everywhere else.
  const sections = tableSections(usersInRoom);

  return (
    <View onLayout={onLayout} style={[topBarStyles.wrapper, { backgroundColor: theme.topBg, paddingTop: insets.top }]}>
      {/* ── Main header row ──────────────────────────────────────────────── */}
      <View style={[topBarStyles.headerRow, { borderBottomColor: theme.border }]}>
        {/* Back button */}
        <Pressable
          onPress={onBack}
          accessibilityRole="button"
          accessibilityLabel={t('topBar.back')}
          hitSlop={10}
          style={({ pressed }) => [topBarStyles.backBtn, pressed && topBarStyles.btnPressed]}
        >
          <IconArrowLeft size={22} color={theme.tabActive} />
        </Pressable>

        {/* Business icon + name + active count */}
        <View style={topBarStyles.titleArea}>
          <BusinessIcon iconUrl={business.icon_url} emoji={business.icon_emoji} size={28} radius={8} emojiStyle={topBarStyles.emoji} />
          <View style={topBarStyles.titleText}>
            <Text maxFontSizeMultiplier={typeCap('button')} style={[topBarStyles.businessName, { color: theme.bubbleInText }]} numberOfLines={2}>
              {business.name}
            </Text>
            <Text maxFontSizeMultiplier={typeCap('caption')} style={[topBarStyles.activeCount, { color: theme.tabInactive }]} numberOfLines={2}>
              {t('topBar.peopleHere', { count: activeCount })}
            </Text>
          </View>
        </View>

        {/* Action buttons: one group with no gap (each is 40 px wide), so the glyphs sit ~18 px apart. */}
        <View style={topBarStyles.actions}>
        {/* 💬 Messages (red dot = unread DMs) */}
        {onMessagesPress ? (
          <Pressable
            onPress={onMessagesPress}
            accessibilityRole="button"
            accessibilityLabel={hasUnreadDms ? t('topBar.messagesUnread') : t('topBar.messages')}
            style={({ pressed }) => [topBarStyles.iconBtn, pressed && topBarStyles.btnPressed]}
          >
            <IconMessageCircle size={22} color={theme.tabActive} />
            {hasUnreadDms ? (
              <View
                testID="chat-messages-dot"
                style={[topBarStyles.dot, { backgroundColor: palette.danger, borderColor: theme.topBg }]}
              />
            ) : null}
          </Pressable>
        ) : null}

        {/* 🔔 notifications (badge = unread) */}
        {onBellPress ? (
          <Pressable
            onPress={onBellPress}
            accessibilityRole="button"
            accessibilityLabel={t('topBar.notifications', { count: unreadCount })}
            style={({ pressed }) => [topBarStyles.iconBtn, pressed && topBarStyles.btnPressed]}
          >
            <IconBell size={22} color={theme.tabActive} />
            {unreadCount > 0 ? (
              <View style={[topBarStyles.badge, { backgroundColor: palette.danger }]}>
                <Text maxFontSizeMultiplier={typeCap('caption')} style={[topBarStyles.badgeText, { color: palette.onBrand }]}>
                  {unreadCount > 9 ? '9+' : String(unreadCount)}
                </Text>
              </View>
            ) : null}
          </Pressable>
        ) : null}

        {/* 🍴 the venue's menu — only when business.menu_enabled */}
        {business.menu_enabled ? (
          <Pressable
            onPress={onMenuPress}
            accessibilityRole="button"
            accessibilityLabel={t('topBar.openMenu')}
            style={({ pressed }) => [topBarStyles.iconBtn, pressed && topBarStyles.btnPressed]}
          >
            <IconToolsKitchen2 size={22} color={theme.tabActive} />
          </Pressable>
        ) : null}

        {onMorePress ? (
          <Pressable
            ref={moreButtonRef}
            testID="chat-more-button"
            onPress={onMorePress}
            accessibilityRole="button"
            accessibilityLabel={t('topBar.moreOptions')}
            style={({ pressed }) => [topBarStyles.iconBtn, pressed && topBarStyles.btnPressed]}
          >
            <IconDots size={22} color={theme.tabActive} />
          </Pressable>
        ) : null}
        </View>
      </View>

      {/* ── SubRoomTabs slot ─────────────────────────────────────────────── */}
      {children}

      {/* ── User avatars row ─────────────────────────────────────────────── */}
      {usersInRoom.length > 0 && !keyboardOpen && (
        <View style={[topBarStyles.avatarsRow, { borderBottomColor: theme.border }]}>
          <ScrollView
            horizontal
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={topBarStyles.avatarsContent}
            style={topBarStyles.avatarsScroll}
            // Web: a ScrollView renders <ul><div>…</div></ul> (no <li>), which fails aria-required-children, so the
            // row is a labelled group there; iOS / Android keep the list role.
            {...(Platform.OS === 'web' ? ({ role: 'group' } as object) : { accessibilityRole: 'list' as const })}
            accessibilityLabel={t('topBar.peopleList')}
          >
            {sections ? (
              (['anchored', 'visiting'] as const).map((group) =>
                group === 'visiting' && sections.visiting.length === 0 ? null : (
                  <React.Fragment key={group}>
                    <View testID={`people-group-${group}`} style={topBarStyles.groupLabel}>
                      <Text maxFontSizeMultiplier={typeCap('caption')} style={[topBarStyles.groupText, { color: theme.bubbleInText }]}>
                        {t(group === 'anchored' ? 'tableRoom.atTable' : 'tableRoom.visiting')} · {sections[group].length}
                      </Text>
                      {sections[group].length === 0 ? (
                        <Text maxFontSizeMultiplier={typeCap('caption')} style={[topBarStyles.groupEmpty, { color: theme.tabInactive }]}>
                          {t('tableRoom.atTableEmpty')}
                        </Text>
                      ) : null}
                    </View>
                    {sections[group].map((u) => (
                      <UserAvatar key={u.id} user={u} theme={theme} onPressUser={onUserPress} />
                    ))}
                  </React.Fragment>
                ),
              )
            ) : (
              usersInRoom.map((u) => (
                <UserAvatar key={u.id} user={u} theme={theme} onPressUser={onUserPress} />
              ))
            )}
          </ScrollView>
          {onGalleryPress ? (
            <Pressable
              testID="people-gallery-button"
              onPress={onGalleryPress}
              accessibilityRole="button"
              accessibilityLabel={t('peopleGallery.openA11y', { count: usersInRoom.length })}
              accessibilityState={{ expanded: galleryOpen }}
              style={({ pressed }) => [topBarStyles.galleryBtn, { borderColor: theme.border, backgroundColor: galleryOpen ? theme.bubbleInBg : 'transparent', opacity: pressed ? 0.6 : 1 }]}
            >
              <IconLayoutGrid size={20} color={galleryOpen ? theme.accent : theme.tabInactive} strokeWidth={1.75} />
            </Pressable>
          ) : null}
        </View>
      )}
    </View>
  );
}

// ── Styles ─────────────────────────────────────────────────────────────────────

const topBarStyles = StyleSheet.create({
  groupLabel: { justifyContent: 'center', maxWidth: 150, paddingHorizontal: 6 },
  groupText: { ...typeStyle('caption'), fontWeight: '700' },
  groupEmpty: { ...typeStyle('caption') },
  wrapper: {
    zIndex: 10,
  },
  headerRow: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 8,
    paddingVertical: 8,
    gap: 8,
    minHeight: 56,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  backBtn: {
    width: 44,
    minHeight: 48,
    borderRadius: 10,
    alignItems: 'center',
    justifyContent: 'center',
  },
  btnPressed: {
    opacity: 0.6,
  },
  titleArea: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    overflow: 'hidden',
  },
  emoji: {
    fontSize: 22,
    lineHeight: 26,
  },
  titleText: {
    flex: 1,
    gap: 0,
  },
  businessName: {
    ...typeStyle('button'),
    fontWeight: '700',
  },
  activeCount: {
    ...typeStyle('caption'),
  },
  // The action buttons (💬 🔔 🍴 ⋯): no gap between them. 40 px wide x 44 px tall: the tall touch target is kept,
  // and there is no horizontal hitSlop (neighbours would overlap).
  actions: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 0,
  },
  iconBtn: {
    width: 40,
    minHeight: 48,
    borderRadius: 10,
    alignItems: 'center',
    justifyContent: 'center',
  },
  // Anchored to the bell's right edge and growing to the right, so a wide "9+" at big text never covers the bell.
  badge: {
    position: 'absolute',
    top: 2,
    left: 22,
    minWidth: 18,
    minHeight: 18,
    borderRadius: 9,
    paddingHorizontal: 4,
    alignItems: 'center',
    justifyContent: 'center',
  },
  badgeText: { ...typeStyle('caption'), fontWeight: '700' },
  dot: {
    position: 'absolute',
    top: 9,
    right: 8,
    width: 10,
    height: 10,
    borderRadius: 5,
    borderWidth: 1.5,
  },
  avatarsRow: {
    flexDirection: 'row',
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  avatarsScroll: {
    flex: 1,
  },
  // 44 pt touch area: the icon sits in a 36 pt rounded box with 4 pt of room around it.
  galleryBtn: {
    width: 44,
    height: 44,
    marginHorizontal: 6,
    borderRadius: 12,
    borderWidth: StyleSheet.hairlineWidth,
    alignItems: 'center',
    justifyContent: 'center',
  },
  avatarsContent: {
    paddingVertical: 8,
    paddingHorizontal: 12,
    alignItems: 'center',
  },
  emptyAvatars: {
    paddingHorizontal: 4,
    opacity: 0.5,
  },
});
