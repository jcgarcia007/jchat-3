/**
 * Names at a venue (migration 301) for the business panel and the reports queue. Pure: the client is passed in.
 * Staff see "nickname (@username)"; everybody else's name is the one they chose for the venue.
 */

export interface VenueNameRow {
  id: string;
  display_name: string | null;
  username: string | null;
  mode: string | null;
}

export function panelName(row: VenueNameRow): string {
  const name = row.display_name?.trim() || (row.username ? `@${row.username}` : "");
  return row.mode === "nickname" && row.username ? `${name} (@${row.username})` : name;
}

const isMissingFunction = (error: { code?: string; message?: string }) =>
  error.code === "PGRST202" || error.code === "42883" || /could not find the function/i.test(error.message ?? "");

/* eslint-disable @typescript-eslint/no-explicit-any */
/** id → label. A failed call gives no names (never fall back to the real name of somebody using a nickname). */
export async function panelNameMap(db: any, businessId: string, ids: readonly string[]): Promise<Record<string, string>> {
  const names: Record<string, string> = {};
  for (let i = 0; i < ids.length; i += 200) {
    const batch = ids.slice(i, i + 200);
    const { data, error } = await db.rpc("venue_staff_names", { p_business: businessId, p_ids: batch });
    let rows = (data ?? []) as VenueNameRow[];
    if (error) {
      if (!isMissingFunction(error)) continue;
      // a server without migration 301: names as before
      const res = await db.from("public_profiles").select("id, display_name, username").in("id", batch);
      rows = ((res.data ?? []) as Omit<VenueNameRow, "mode">[]).map((p) => ({ ...p, mode: "name" }));
    }
    for (const row of rows) {
      const label = panelName(row);
      if (label) names[row.id] = label;
    }
  }
  return names;
}

/** The nickname somebody was using at the venue of a report, from its snapshot; null if they used their name. */
export function snapshotVenue(snapshot: Record<string, unknown> | null): { name: string; nickname: string; inferred: boolean } | null {
  const venue = snapshot?.venue as { business_name?: unknown; nickname?: unknown; mode?: unknown; inferred?: unknown } | undefined;
  if (!venue || venue.mode !== "nickname" || typeof venue.nickname !== "string" || !venue.nickname) return null;
  return { name: typeof venue.business_name === "string" ? venue.business_name : "", nickname: venue.nickname, inferred: venue.inferred === true };
}
