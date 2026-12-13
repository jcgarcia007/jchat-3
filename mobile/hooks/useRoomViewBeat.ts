/**
 * JChat 3.0 — tells the server which room is on screen (migration 299): when it opens, every 60 s, and "none" when the person
 * leaves the chat or the app goes to the background. Signing out clears it in AuthContext, while there is still a session.
 */

import { useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import { clearRoomView, touchRoomView } from '../services/roomViews';
import { createRoomViewBeat } from '../utils/tableRoomPeople';

export function useRoomViewBeat(roomId: string | null): void {
  const [beat] = useState(() =>
    createRoomViewBeat({
      touch: (id) => void touchRoomView(id),
      clear: () => void clearRoomView(),
      setRepeat: (fn, ms) => setInterval(fn, ms),
      clearRepeat: (handle) => clearInterval(handle as ReturnType<typeof setInterval>),
    }),
  );
  const [inBackground, setInBackground] = useState(() => AppState.currentState === 'background');
  const roomRef = useRef<string | null>(null);

  useEffect(() => {
    const sub = AppState.addEventListener('change', (next) => setInBackground(next === 'background'));
    return () => sub.remove();
  }, []);

  roomRef.current = inBackground ? null : roomId;
  useEffect(() => {
    beat.update(roomRef.current);
  }, [beat, roomId, inBackground]);
  useEffect(() => () => beat.update(null), [beat]);
}
