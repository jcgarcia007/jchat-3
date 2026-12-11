/**
 * JChat 3.0 — useRoomPresence: who is in the venue's chat, from the server (room_present_people, migration 291; room_present_users, migration 282, as the fallback).
 *
 * Asks when the room opens, every 60 s, when the app returns to the foreground, when `refreshKey` changes and shortly after
 * `signal()` (the presence channel said that something changed). No calls while disabled or in the background. A failed
 * call keeps the last list; an empty answer is a normal state. The schedule is utils/presentPoller.ts.
 */

import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import { fetchRoomPresentPeople } from '../services/venuePresence';
import { createPresentPoller } from '../utils/presentPoller';
import { PRESENCE_SIGNAL_DEBOUNCE_MS, createSignalDebounce, type PresentPerson } from '../utils/roomPresence';

const EMPTY: PresentPerson[] = [];

export function useRoomPresence(options: { roomId: string; enabled: boolean; fallbackName: string; refreshKey?: string }): {
  people: PresentPerson[];
  signal: () => void;
} {
  const { roomId, enabled, fallbackName, refreshKey } = options;
  const [answer, setAnswer] = useState<{ roomId: string; people: PresentPerson[] } | null>(null);
  const fallbackRef = useRef(fallbackName);
  fallbackRef.current = fallbackName;
  const signalRef = useRef<(() => void) | null>(null);
  const triggerRef = useRef<(() => void) | null>(null);

  useEffect(() => {
    if (!enabled || !roomId) {
      setAnswer(null);
      return undefined;
    }
    const setTimer = (fn: () => void, ms: number) => setTimeout(fn, ms);
    const clearTimer = (handle: unknown) => clearTimeout(handle as ReturnType<typeof setTimeout>);
    const poller = createPresentPoller<PresentPerson[]>({
      fetch: () => fetchRoomPresentPeople(roomId, fallbackRef.current),
      isForeground: () => AppState.currentState === 'active',
      onResult: (people) => { if (people) setAnswer({ roomId, people }); },
      now: () => Date.now(),
      setTimer,
      clearTimer,
      setRepeat: (fn, ms) => setInterval(fn, ms),
      clearRepeat: (handle) => clearInterval(handle as ReturnType<typeof setInterval>),
      minGapMs: PRESENCE_SIGNAL_DEBOUNCE_MS,
    });
    const debounce = createSignalDebounce(poller.trigger, setTimer, clearTimer);
    signalRef.current = debounce.signal;
    triggerRef.current = poller.trigger;
    const sub = AppState.addEventListener('change', (next) => {
      if (next === 'active') poller.trigger();
    });
    poller.start();
    return () => {
      sub.remove();
      debounce.cancel();
      poller.stop();
      signalRef.current = null;
      triggerRef.current = null;
    };
  }, [enabled, roomId]);

  useEffect(() => {
    triggerRef.current?.();
  }, [refreshKey]);

  const signal = useCallback(() => signalRef.current?.(), []);
  return { people: enabled && answer?.roomId === roomId ? answer.people : EMPTY, signal };
}
