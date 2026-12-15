/**
 * JChat 3.0 — a server call the person must not wait on for long (pure). True when it went through; false on an error, an
 * exception or after `timeoutMs`. Never throws.
 */
export async function bestEffortWithin(run: () => PromiseLike<{ error: unknown }>, timeoutMs: number): Promise<boolean> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const call = Promise.resolve()
    .then(run)
    .then(({ error }) => !error, () => false);
  const limit = new Promise<boolean>((resolve) => {
    timer = setTimeout(() => resolve(false), timeoutMs);
  });
  try {
    return await Promise.race([call, limit]);
  } finally {
    clearTimeout(timer);
  }
}
