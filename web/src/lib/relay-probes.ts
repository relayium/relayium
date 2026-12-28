import { measureRelay, type RelayEntry } from "./ice";

// Coalesce identical allocations. Optionally reuse a successful timing for
// a short burst on the same network. No persisted routing decisions. Room
// ownership is checked again by the caller before publishing each result.
export function relayProbes(probe = measureRelay, reuseMs = 0) {
  const pending = new Map<string, Promise<number | null>>();
  const recent = new Map<string,{at:number; value:number}>();
  let network = 0;
  return {
    reset() { network++; pending.clear(); recent.clear(); },
    run(entry: RelayEntry) {
      const epoch = network;
      const key = JSON.stringify([entry.id, entry.iceServers]);
      const sample = recent.get(key);
      if (sample && performance.now()-sample.at < reuseMs) return Promise.resolve(sample.value);
      const live = pending.get(key);
      if (live) return live;
      const attempt = probe(entry)
        .then(value => {
          if(epoch !== network) return null;
          if(reuseMs > 0 && value !== null && recent.size < 32){
            const entry={at:performance.now(),value};
            recent.set(key,entry);
            setTimeout(()=>{if(recent.get(key)===entry) recent.delete(key);},reuseMs);
          }
          return value;
        }, () => null)
        .finally(() => { if (pending.get(key) === attempt) pending.delete(key); });
      if (pending.size < 32) pending.set(key, attempt);
      return attempt;
    },
  };
}
