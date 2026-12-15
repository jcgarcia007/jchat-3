/**
 * JChat 3.0 — usePresenceChannels
 *
 * The chat's presence channels, used ONLY as a "something changed" signal (MOB-1).
 *
 * These are public Realtime topics, so nothing about a person travels on them: each connection tracks a constant payload
 * under a random key, and what others publish is never read (older builds still publish identities: ignored). Who is in
 * the room comes from the server (hooks/useRoomPresence.ts → room_present_users).
 *
 *   • MAIN    — the business's main room.
 *   • ANCHOR  — the room the user entered by (route.params.id). Skipped when it equals MAIN.
 *
 * The channels do not depend on the sub-chat on screen, so they never re-mount when the user switches rooms.
 *
 * AppState (option a): on returning to foreground ('active') we re-emit the presence track on live channels and rebuild
 * any channel whose socket dropped while backgrounded. We never untrack on 'background'.
 */

import { useEffect, useRef, useState } from 'react';
import { AppState, type AppStateStatus } from 'react-native';
import type { RealtimeChannel } from '@supabase/supabase-js';

import { supabase, isSupabaseConfigured } from '../../services/supabase';
import { PRESENCE_SIGNAL_PAYLOAD, presenceConnectionKey } from '../../utils/roomPresence';

interface UsePresenceChannelsArgs {
  /** The business's main room id (from the sub-rooms query; may be undefined until it resolves). */
  mainRoomId: string | undefined;
  /** The entry room id (route.params.id). Stable for the whole session. */
  anchorRoomId: string;
  /** Signed in at all (nothing is published otherwise). */
  signedIn: boolean;
  /** Gate: don't mount channels until the user has entered the room. */
  entryVisible: boolean;
  /** Someone joined, left or the state synced. Carries no data on purpose. */
  onChange: () => void;
}

type PresenceListener = () => void;

interface PresenceEntry {
  channel: RealtimeChannel;
  refs: number;
  listeners: Set<PresenceListener>;
  /** This connection's random presence key. */
  key: string;
}

/** What a caller holds: release it when done (the channel is torn down with the last holder). */
interface PresenceHandle {
  roomId: string;
  channel: RealtimeChannel;
  listener: PresenceListener;
}

// Presence NEEDS a shared topic (all devices join the same `presence:<roomId>`), so unlike the
// postgres_changes channels it can't be uniquified. supabase.channel(name) returns the EXISTING
// channel for a topic, and .on() after subscribe() throws — so two overlapping subscribers (an effect
// re-running while the previous run is still awaiting) crashed. Hence one channel per room, shared by
// reference count, and every create/remove of a topic runs one at a time on a per-room queue.
const presenceEntries = new Map<string, PresenceEntry>();
const presenceQueues = new Map<string, Promise<unknown>>();

function enqueuePresence<T>(roomId: string, task: () => Promise<T>): Promise<T> {
  const previous = presenceQueues.get(roomId) ?? Promise.resolve();
  const next = previous.catch(() => undefined).then(task);
  presenceQueues.set(roomId, next);
  return next;
}

// Subscribe + track on a room channel (shared, reference-counted). `onChange` fires on every sync/join/leave.
function acquirePresence(roomId: string, onChange: PresenceListener): Promise<PresenceHandle> {
  return enqueuePresence(roomId, async () => {
    let existing = presenceEntries.get(roomId);
    if (existing && (existing.channel.state === 'closed' || existing.channel.state === 'errored')) {
      // A channel that died under us (socket error, removed elsewhere) can never track again: start over.
      const listeners = existing.listeners;
      presenceEntries.delete(roomId);
      try { await supabase.removeChannel(existing.channel); } catch { /* already gone */ }
      listeners.clear();
      existing = undefined;
    }
    if (existing) {
      existing.refs += 1;
      existing.listeners.add(onChange);
      void existing.channel.track(PRESENCE_SIGNAL_PAYLOAD);
      onChange();
      return { roomId, channel: existing.channel, listener: onChange };
    }

    // A channel with this topic that isn't ours (stale after a reconnect) must go first.
    const name = `presence:${roomId}`;
    const stale = supabase.getChannels().filter((c) => c.topic === `realtime:${name}` || c.topic === name);
    if (stale.length > 0) await Promise.all(stale.map((c) => supabase.removeChannel(c)));

    const key = presenceConnectionKey();
    const channel = supabase.channel(name, { config: { presence: { key } } });
    const entry: PresenceEntry = { channel, refs: 1, listeners: new Set([onChange]), key };
    const changed = () => entry.listeners.forEach((listener) => listener());
    channel
      .on('presence', { event: 'sync' }, changed)
      .on('presence', { event: 'join' }, changed)
      .on('presence', { event: 'leave' }, changed)
      .subscribe((status) => {
        if (status === 'SUBSCRIBED') void channel.track(PRESENCE_SIGNAL_PAYLOAD);
        else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT') {
          console.warn(`[presence] ${name} ${status} — the client retries; the watchdog rebuilds it if it does not come back`);
        }
      });
    presenceEntries.set(roomId, entry);
    return { roomId, channel, listener: onChange };
  });
}

/**
 * Health of the channels this screen holds. A joined channel that does not list us in its own state
 * re-publishes our presence; a channel that is not joined (and not joining) asks for a rebuild.
 * Returns true when a rebuild is needed.
 */
function checkPresenceHealth(handles: PresenceHandle[]): boolean {
  let rebuild = false;
  for (const handle of handles) {
    const entry = presenceEntries.get(handle.roomId);
    if (!entry || entry.channel !== handle.channel) { rebuild = true; continue; }
    const state = entry.channel.state;
    if (state === 'joined') {
      // Only OUR key is looked up; the contents of the state are never read.
      if (!(entry.key in entry.channel.presenceState())) {
        void entry.channel.track(PRESENCE_SIGNAL_PAYLOAD);
        entry.listeners.forEach((listener) => listener());
      }
    } else if (state !== 'joining') {
      rebuild = true;
    }
  }
  return rebuild;
}

function releasePresence(handle: PresenceHandle): Promise<void> {
  return enqueuePresence(handle.roomId, async () => {
    const entry = presenceEntries.get(handle.roomId);
    if (!entry || entry.channel !== handle.channel) return;
    entry.listeners.delete(handle.listener);
    entry.refs -= 1;
    if (entry.refs > 0) return;
    presenceEntries.delete(handle.roomId);
    try {
      await entry.channel.untrack();
    } catch {
      // the socket may already be gone; removing the channel below is what matters
    }
    await supabase.removeChannel(entry.channel);
  });
}

export function usePresenceChannels({
  mainRoomId,
  anchorRoomId,
  signedIn,
  entryVisible,
  onChange,
}: UsePresenceChannelsArgs): void {
  // Bumped to force a clean rebuild of channels whose socket dropped.
  const [refreshTick, setRefreshTick] = useState(0);

  const mainRef = useRef<RealtimeChannel | null>(null);
  const anchorRef = useRef<RealtimeChannel | null>(null);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;
  const listenerRef = useRef<PresenceListener>(() => onChangeRef.current());

  // Bounded retry after a failed join (up to 5 tries, 3 s apart); a success resets it.
  const retriesRef = useRef(0);
  const retryLater = () => {
    if (retriesRef.current >= 5) return;
    retriesRef.current += 1;
    setTimeout(() => setRefreshTick((tick) => tick + 1), 3000);
  };

  useEffect(() => {
    if (!isSupabaseConfigured || entryVisible || !signedIn || !mainRoomId) return;

    let cancelled = false;
    const handles: PresenceHandle[] = [];

    void (async () => {
      try {
        const main = await acquirePresence(mainRoomId, listenerRef.current);
        if (cancelled) { void releasePresence(main); return; }
        mainRef.current = main.channel;
        handles.push(main);
        retriesRef.current = 0;

        if (anchorRoomId !== mainRoomId) {
          const anchor = await acquirePresence(anchorRoomId, listenerRef.current);
          if (cancelled) { void releasePresence(anchor); return; }
          anchorRef.current = anchor.channel;
          handles.push(anchor);
        }
      } catch (error) {
        // A failed subscribe used to leave the user silently absent: log it and retry (bounded).
        console.warn('[presence] could not join the room channels:', error);
        retryLater();
      }
    })();

    return () => {
      cancelled = true;
      for (const handle of handles) void releasePresence(handle);
      mainRef.current = null;
      anchorRef.current = null;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mainRoomId, anchorRoomId, signedIn, entryVisible, refreshTick]);

  // ── Watchdog: heal a channel that is silently dead or that does not list us ────
  // Every 20 s: a joined channel missing our own key re-publishes our presence; a channel that is neither
  // joined nor joining (or never got created) is rebuilt. This keeps the change signal from going quiet
  // after a socket hiccup.
  const watchedRef = useRef({ mainRoomId, anchorRoomId });
  watchedRef.current = { mainRoomId, anchorRoomId };
  const missedRef = useRef(0);
  useEffect(() => {
    if (!isSupabaseConfigured || entryVisible || !signedIn) return undefined;
    const timer = setInterval(() => {
      const w = watchedRef.current;
      const wanted: Array<[string | null | undefined, RealtimeChannel | null]> = [
        [w.mainRoomId, mainRef.current],
        [w.anchorRoomId !== w.mainRoomId ? w.anchorRoomId : null, anchorRef.current],
      ];
      const handles: PresenceHandle[] = [];
      let missing = false;
      for (const [roomId, channel] of wanted) {
        if (!roomId) continue;
        if (!channel) { missing = true; continue; }
        handles.push({ roomId, channel, listener: listenerRef.current });
      }
      // A channel that should exist but is still not there on two consecutive checks is rebuilt.
      missedRef.current = missing ? missedRef.current + 1 : 0;
      if (checkPresenceHealth(handles) || missedRef.current >= 2) {
        missedRef.current = 0;
        setRefreshTick((tick) => tick + 1);
      }
    }, 20_000);
    return () => clearInterval(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [entryVisible, signedIn]);

  // ── AppState: re-track on foreground; rebuild any dropped channel ───────────
  useEffect(() => {
    const onChange = (next: AppStateStatus) => {
      if (next !== 'active') return; // option (a): do nothing on background
      const channels = [mainRef.current, anchorRef.current].filter(
        (c): c is RealtimeChannel => c !== null,
      );
      let needsRebuild = false;
      for (const ch of channels) {
        if (ch.state === 'joined') {
          void ch.track(PRESENCE_SIGNAL_PAYLOAD); // socket alive → cheap re-emit
        } else {
          needsRebuild = true; // socket/channel dropped → rebuild clean
        }
      }
      if (needsRebuild) setRefreshTick((t) => t + 1);
    };
    const sub = AppState.addEventListener('change', onChange);
    return () => sub.remove();
  }, []);
}

/**
 * "Something changed" for the others, also when no chat screen is open (leaving from the venue bar): join the room's signal
 * channel for a moment and leave it, so their lists ask the server again right away. Carries no data. Never throws.
 */
export async function signalPresenceChange(roomId: string): Promise<void> {
  if (!isSupabaseConfigured || !roomId) return;
  try {
    const handle = await acquirePresence(roomId, () => undefined);
    setTimeout(() => void releasePresence(handle).catch(() => undefined), PRESENCE_PULSE_MS);
  } catch {
    // Best effort: their list also refreshes by itself every minute.
  }
}

const PRESENCE_PULSE_MS = 2000;
