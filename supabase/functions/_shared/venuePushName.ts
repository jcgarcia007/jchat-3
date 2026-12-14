// The name of a person in a push that belongs to a venue (migration 301, venue_push_name).
// No migration yet → the public name, as before. Any other failure → null (neutral text): never the real name of somebody
// who may be using a nickname.

interface RpcClient {
  // deno-lint-ignore no-explicit-any
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<any>;
}

export async function venuePushName(
  admin: RpcClient,
  businessId: string | null,
  userId: string,
  publicName: () => Promise<string | null>,
): Promise<string | null> {
  if (!businessId) return await publicName();
  try {
    const { data, error } = await admin.rpc("venue_push_name", { p_business: businessId, p_user: userId });
    if (error) return error.code === "PGRST202" || error.code === "42883" ? await publicName() : null;
    return typeof data === "string" && data.trim() ? data.trim() : null;
  } catch {
    return null;
  }
}
