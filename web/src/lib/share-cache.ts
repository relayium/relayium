// Cache API entries have no automatic expiration. Also check age on read,
// since an installed service worker can go a long time without reactivation.
export const SHARE_CACHE = "relayium-share";
export function freshShare(token: string, now = Date.now()): boolean {
  const stamp = /^([0-9a-z]+)-[0-9a-z]+$/.exec(token);
  if (!stamp) return false;
  const age = now - parseInt(stamp[1]!, 36);
  return age >= 0 && age < 24 * 60 * 60 * 1000;
}

export async function sweepShares(all = false): Promise<void> {
  if (typeof window === "undefined" || !("caches" in window)) return;
  try {
    const cache = await caches.open(SHARE_CACHE);
    for (const entry of await cache.keys()) {
      const token = /^\/__shared__\/([^/]+)\//.exec(new URL(entry.url).pathname)?.[1];
      if (token && (all || !freshShare(token))) {
        try { await cache.delete(entry); } catch { /* keep clearing other files */ }
      }
    }
  } catch { /* best effort when the browser blocks storage */ }
}
