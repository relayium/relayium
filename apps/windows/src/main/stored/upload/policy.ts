/** Optional values confirmed at publication. Never copy the response object
 * into the journal or across IPC, and never turn a missing limit into zero. */
export interface SharePolicy {
  readonly maxDownloads?: number;
  readonly ttlSeconds?: number;
}

export function sharePolicy(source: object, requestedBurn = false): SharePolicy {
  const { maxDownloads, ttlSeconds } = source as Record<string, unknown>;
  const count = typeof maxDownloads === "number" && Number.isSafeInteger(maxDownloads) && maxDownloads >= 0
    ? maxDownloads : requestedBurn ? 1 : undefined;
  return {
    ...(count === undefined ? {} : { maxDownloads: count }),
    ...(typeof ttlSeconds === "number" && Number.isSafeInteger(ttlSeconds) && ttlSeconds > 0 ? { ttlSeconds } : {}),
  };
}
