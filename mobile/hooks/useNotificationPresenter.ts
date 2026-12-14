/**
 * JChat 3.0 — useNotificationPresenter
 *
 * One place that turns notification rows into what the user sees (icon, text) and where a tap goes.
 * Used by the Messages tab and by the chat's bell sheet, so both read the same.
 */

import { useCallback, useMemo } from 'react';
import { useTranslation } from 'react-i18next';
import {
  IconBell,
  IconBellRinging,
  IconBuildingStore,
  IconCalendarCheck,
  IconCalendarPlus,
  IconCalendarX,
  IconGift,
  IconHeart,
  IconMessage,
  IconMessage2,
  IconReceipt,
  IconStar,
  IconUserCheck,
  IconUserMinus,
  IconUserPlus,
  type Icon,
} from '@tabler/icons-react-native';

import { formatReservationWhen } from '../utils/reservationWhen';
import { useMatchNotificationLabels } from './useMatchNotificationLabels';
import {
  isMatchNotificationType,
  isSocialNotificationType,
  type NotificationRoute,
  type NotificationRow,
  type NotificationType,
} from '../services/notifications';

export const NOTIFICATION_ICONS: Record<NotificationType, Icon> = {
  follower: IconUserPlus,
  dm: IconMessage,
  like: IconHeart,
  comment: IconMessage2,
  work_alert: IconBell,
  match_like: IconHeart,
  match_super: IconStar,
  match_match: IconHeart,
  match_new_people: IconHeart,
  order_status: IconReceipt,
  gift_offer: IconGift,
  gift_response: IconGift,
  match_photo_approved: IconHeart,
  match_photo_rejected: IconBell,
  business_closed: IconBuildingStore,
  reservation_cancelled: IconCalendarX,
  staff_added: IconUserCheck,
  staff_removed: IconUserMinus,
  reservation_confirmed: IconCalendarCheck,
  reservation_rejected: IconCalendarX,
  reservation_requested: IconCalendarPlus,
  reservation_reminder: IconBellRinging,
  reservation_cancelled_by_customer: IconCalendarX,
};

/** The venue name a D4 notice carries in its own payload (the venue is no longer readable by the client once closed). */
function businessNameFromPayload(payload: Record<string, unknown> | null): string {
  const name = payload?.business_name;
  return typeof name === 'string' && name.trim() ? name.trim() : 'JChat';
}

function actorName(payload: Record<string, unknown> | null, fallback: string): string {
  for (const key of ['actor_name', 'from_name', 'username', 'display_name'] as const) {
    const value = payload?.[key];
    if (typeof value === 'string' && value.trim()) return value.trim();
  }
  return fallback;
}

/** Minimal navigation surface: the screens a notification can open. */
export interface NotificationNavigation {
  navigate: (...args: never[]) => void;
}

/** Opens the screen a notification points to. `nav` is a Main-stack navigation object. */
export function openNotificationRoute(
  nav: { navigate: (screen: string, params?: unknown) => void },
  route: NotificationRoute,
): void {
  if (route.screen === 'MyOrders') nav.navigate('MyOrders');
  else if (route.screen === 'MyReservations') nav.navigate('MyReservations');
  else nav.navigate(route.screen, route.params);
}

export function useNotificationPresenter(notifications: NotificationRow[]) {
  const translation = useTranslation('social');
  const { t, i18n } = translation;
  const matchLabels = useMatchNotificationLabels(notifications);

  /** Rows that are shown (social + order/gift types; Match rows of venues with Match off are hidden). */
  const visible = useMemo(
    () =>
      notifications.filter((notification) => {
        if (!isSocialNotificationType(notification.type)) return false;
        if (isMatchNotificationType(notification.type)) {
          const businessId = notification.payload?.business_id;
          if (typeof businessId === 'string' && matchLabels.enabledBusinesses && !matchLabels.enabledBusinesses.has(businessId)) {
            return false;
          }
        }
        return true;
      }),
    [notifications, matchLabels.enabledBusinesses],
  );

  const textFor = useCallback(
    (notification: NotificationRow): string => {
      if (!isSocialNotificationType(notification.type)) return '';
      const payload = notification.payload;
      const businessId = payload?.business_id;
      // Match and gift notices use the name the person chose at that venue ("venue|person"), never their public one.
      const nameOf = (id: unknown): string => {
        if (typeof id !== 'string') return t('messages.someone');
        const venueName = typeof businessId === 'string' && /^(match|gift)_/.test(notification.type) ? matchLabels.userNames[`${businessId}|${id}`] : undefined;
        return (venueName ?? matchLabels.userNames[id]) || t('messages.someone');
      };
      const businessName =
        (typeof payload?.business_name === 'string' && payload.business_name) ||
        (typeof businessId === 'string' && matchLabels.businessNames[businessId]) ||
        '';

      if (isMatchNotificationType(notification.type)) {
        const userId = payload?.from_user_id ?? payload?.other_user_id;
        const key = {
          match_like: 'matchLike',
          match_super: 'matchSuper',
          match_match: 'matchMatch',
          match_new_people: 'matchNewPeople',
        }[notification.type as 'match_like' | 'match_super' | 'match_match' | 'match_new_people'];
        return t(`messages.notif.${key}`, { name: nameOf(userId), business: businessName });
      }

      if (notification.type === 'match_photo_approved') {
        return payload?.present === true && businessName
          ? t('messages.notif.matchPhotoApprovedHere', { business: businessName })
          : t('messages.notif.matchPhotoApproved');
      }

      if (notification.type === 'match_photo_rejected') return t('messages.notif.matchPhotoRejected');

      if (notification.type === 'order_status') {
        const status = typeof payload?.status === 'string' ? payload.status : '';
        const n = payload?.order_number ?? '';
        const toTable = payload?.order_type === 'table';
        // A claimed web order arrives as 'confirmed' (paid) or 'pending' — not only the kitchen states below.
        if (status === 'pending') return t('messages.notif.orderPending', { n });
        if (status === 'confirmed') return t('messages.notif.orderConfirmed', { n });
        if (status === 'preparing') return t('messages.notif.orderPreparing', { n });
        if (status === 'ready') return t(toTable ? 'messages.notif.orderReadyTable' : 'messages.notif.orderReady', { n });
        if (status === 'delivered') return t('messages.notif.orderDelivered', { n });
        if (status === 'cancelled') return t('messages.notif.orderCancelled', { n });
        return t('messages.notif.orderGeneric', { n });
      }

      if (notification.type === 'business_closed') {
        return t('messages.notif.businessClosed', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'reservation_cancelled') {
        const when = formatReservationWhen(payload?.reserved_at, payload?.timezone, i18n.language);
        return when
          ? t('messages.notif.reservationCancelled', { business: businessNameFromPayload(payload), date: when.date, time: when.time })
          : t('messages.notif.reservationCancelledNoDate', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'staff_added') {
        const role = typeof payload?.role_label === 'string' ? payload.role_label.trim() : '';
        return role
          ? t('messages.notif.staffAdded', { business: businessNameFromPayload(payload), role })
          : t('messages.notif.staffAddedNoRole', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'staff_removed') {
        return t('messages.notif.staffRemoved', { business: businessNameFromPayload(payload) });
      }

      // M3 (migration 274): reservation answers, requests and reminders. Dates and times are the venue's (payload.timezone).
      if (notification.type === 'reservation_confirmed') {
        const when = formatReservationWhen(payload?.reserved_at, payload?.timezone, i18n.language);
        return when
          ? t('messages.notif.reservationConfirmed', { business: businessNameFromPayload(payload), date: when.date, time: when.time })
          : t('messages.notif.reservationConfirmedNoDate', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'reservation_rejected') {
        return t('messages.notif.reservationRejected', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'reservation_requested') {
        const when = formatReservationWhen(payload?.reserved_at, payload?.timezone, i18n.language);
        const count = Number(payload?.party_size);
        return when && Number.isFinite(count) && count >= 1
          ? t('messages.notif.reservationRequested', { count, date: when.date, time: when.time })
          : t('messages.notif.reservationRequestedNoDate');
      }

      // Lote 2 (migration 277): the customer cancelled; for the owner / staff. The name is the customer's display name (or username) from the payload.
      if (notification.type === 'reservation_cancelled_by_customer') {
        const rawName = typeof payload?.customer_name === 'string' ? payload.customer_name.trim() : '';
        const name = rawName || t('messages.notif.reservationCancelledByCustomerGuest');
        const when = formatReservationWhen(payload?.reserved_at, payload?.timezone, i18n.language);
        return when
          ? t('messages.notif.reservationCancelledByCustomer', { name, date: when.date, time: when.time })
          : t('messages.notif.reservationCancelledByCustomerNoDate', { name });
      }

      if (notification.type === 'reservation_reminder') {
        const count = Number(payload?.party_size);
        if (Number(payload?.hours_before) === 2) {
          return Number.isFinite(count) && count >= 1
            ? t('messages.notif.reservationReminder2h', { business: businessNameFromPayload(payload), count })
            : t('messages.notif.reservationReminder2hNoCount', { business: businessNameFromPayload(payload) });
        }
        const when = formatReservationWhen(payload?.reserved_at, payload?.timezone, i18n.language);
        return when
          ? t('messages.notif.reservationReminder24h', { business: businessNameFromPayload(payload), time: when.time })
          : t('messages.notif.reservationReminder24hNoTime', { business: businessNameFromPayload(payload) });
      }

      if (notification.type === 'gift_offer') {
        return t('messages.notif.giftOffer', { name: nameOf(payload?.from_user_id), business: businessName });
      }

      if (notification.type === 'gift_response') {
        const result = payload?.result;
        if (result === 'accepted') return t('messages.notif.giftAccepted', { name: nameOf(payload?.to_user_id) });
        if (result === 'declined') return t('messages.notif.giftDeclined', { name: nameOf(payload?.to_user_id) });
        if (result === 'expired') return t('messages.notif.giftExpired', { name: nameOf(payload?.to_user_id) });
        if (result === 'paid') return t('messages.notif.giftPaid');
        return t('messages.notif.giftGeneric');
      }

      return t(`messages.notif.${notification.type === 'work_alert' ? 'workAlert' : notification.type}`, {
        name: actorName(payload, t('messages.someone')),
      });
    },
    [t, i18n.language, matchLabels],
  );

  return { visible, textFor, translation, matchLabels };
}
