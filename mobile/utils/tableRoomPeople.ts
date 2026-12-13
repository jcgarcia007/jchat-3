/**
 * JChat 3.0 — the people of a table's subchat (migration 299): "At this table" and "Visiting", and the heartbeat that says which
 * room is on screen. Pure: no I/O, runs in Node tests.
 */

import { parsePresentRows, type PresentPerson } from './roomPresence';

export type RoomRelation = 'anchored' | 'visiting' | 'present';

export function parseTableRoomRows(data: unknown, fallbackName: string): PresentPerson[] | null {
  const relations = new Map<string, RoomRelation>();
  if (Array.isArray(data)) {
    for (const row of data as Record<string, unknown>[]) {
      if (!row || typeof row.id !== 'string') continue;
      const relation = row.relation;
      relations.set(row.id, relation === 'anchored' || relation === 'visiting' ? relation : 'present');
    }
  }
  return parsePresentRows(data, fallbackName)?.map((person) => ({ ...person, relation: relations.get(person.id) ?? 'present' })) ?? null;
}

/** The two groups of a table's room, or null when the list has none (main room, room without a table, server without 299). */
export function tableSections<T extends { relation?: RoomRelation }>(people: T[]): { anchored: T[]; visiting: T[] } | null {
  const anchored = people.filter((p) => p.relation === 'anchored');
  const visiting = people.filter((p) => p.relation === 'visiting');
  return anchored.length + visiting.length > 0 ? { anchored, visiting } : null;
}

/** How often the open room is renewed; the server forgets a view after 3 minutes without it. */
export const ROOM_VIEW_BEAT_MS = 60_000;

export interface RoomViewBeatDeps {
  touch: (roomId: string) => void;
  clear: () => void;
  setRepeat: (fn: () => void, ms: number) => unknown;
  clearRepeat: (handle: unknown) => void;
}

export function createRoomViewBeat(deps: RoomViewBeatDeps) {
  let current: string | null = null;
  let timer: unknown = null;
  const stopTimer = () => {
    if (timer !== null) deps.clearRepeat(timer);
    timer = null;
  };
  return {
    /** The room on screen now, or null (left the chat, background). */
    update(roomId: string | null): void {
      if (roomId === current) return;
      const had = current;
      current = roomId;
      stopTimer();
      if (roomId) {
        deps.touch(roomId);
        timer = deps.setRepeat(() => deps.touch(roomId), ROOM_VIEW_BEAT_MS);
      } else if (had) {
        deps.clear();
      }
    },
    /** No session any more: stop without calling the server. */
    drop(): void {
      current = null;
      stopTimer();
    },
  };
}

export type SectionRow<T> =
  | { kind: 'header'; key: string; group: 'anchored' | 'visiting'; count: number }
  | { kind: 'empty'; key: string }
  | { kind: 'cards'; key: string; people: T[] };

/** The gallery of a table's room as rows: a title per group and two cards per row. An empty "visiting" group is not drawn. */
export function sectionRows<T extends { id: string }>(sections: { anchored: T[]; visiting: T[] }): SectionRow<T>[] {
  const rows: SectionRow<T>[] = [];
  for (const group of ['anchored', 'visiting'] as const) {
    const people = sections[group];
    if (group === 'visiting' && people.length === 0) continue;
    rows.push({ kind: 'header', key: group, group, count: people.length });
    if (people.length === 0) rows.push({ kind: 'empty', key: `${group}-empty` });
    for (let i = 0; i < people.length; i += 2) rows.push({ kind: 'cards', key: people[i].id, people: people.slice(i, i + 2) });
  }
  return rows;
}
