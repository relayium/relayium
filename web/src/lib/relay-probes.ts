import { measureRelay, type RelayEntry } from "./ice";

// Share only concurrent allocations with identical full ICE configuration.
// Nothing persists after settlement, including authentication material. Room
// ownership is checked again by the caller before publishing each result.
export function relayProbes(probe = measureRelay) {
  const pending = new Map<string, Promise<number | null>>();
  let network = 0;
  return {
    reset() { network++; pending.clear(); },
    run(entry: RelayEntry) {
      const epoch = network;
      const key = JSON.stringify([entry.id, entry.iceServers]);
      const live = pending.get(key);
      if (live) return live;
      const attempt = probe(entry)
        .then(value => epoch === network ? value : null, () => null)
        .finally(() => { if (pending.get(key) === attempt) pending.delete(key); });
      if (pending.size < 32) pending.set(key, attempt);
      return attempt;
    },
  };
}
