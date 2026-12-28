import { holdRefresh } from "./app-update.svelte";

let transfers = $state(0);
export const collecting = () => transfers > 0;

// Shared with App's one navigation guard, update notice and wake lock.
export function holdCollection() {
  const release = holdRefresh();
  transfers++;
  return () => {
    release();
    transfers--;
  };
}
