// One window per room. Grow only on completed small objects, reduce on
// sustained latency or a failed request. No retry or request-order changes.
export function smallFileWindow() {
  let slots = 2;
  let fast = 0;
  return {
    get slots() { return slots; },
    record(ms: number, ok: boolean) {
      if (!ok || ms > 2500) {
        slots = Math.max(1, Math.floor(slots / 2));
        fast = 0;
      } else if (ms <= 800) {
        if (++fast >= 4) {
          slots = Math.min(2, slots + 1);
          fast = 0;
        }
      } else fast = 0;
    },
    reset() { slots = 2; fast = 0; },
  };
}
