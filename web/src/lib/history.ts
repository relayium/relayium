// Client-local, best-effort record of recent transfers (this device only —
// never synced, never sent to the server). Purely a convenience log for the
// "recent transfers" panel; corrupt or unavailable storage degrades to an
// empty list rather than throwing.

export const HISTORY_MAX = 20;
const KEY = "relayium.history";
// Opt-OUT flag rather than an opt-in one: the panel has always recorded, and a
// key that only exists once you've touched the setting keeps the default
// unchanged for everyone who never opens it.
const OFF_KEY = "relayium.history.off";

export type HistEntry = {
  id: string;
  name: string;
  size: number;
  direction: "send" | "recv";
  peer: string;
  at: number;
};

function randId(): string {
  return (globalThis.crypto?.randomUUID?.() ?? String(Math.random()).slice(2));
}

// If the preference cannot be persisted, keep this page opted out. A
// storage error must not silently re-enable recording once space returns.
let pageDisabled = false;

export function historyEnabled(): boolean {
  if (pageDisabled) return false;
  try { return localStorage.getItem(OFF_KEY) !== "1"; }
  catch { return false; }
}

export function setHistoryEnabled(on: boolean): boolean {
  pageDisabled = !on;
  try {
    if (on) localStorage.removeItem(OFF_KEY);
    else {
      // Release old history before allocating the opt-out key on a full origin.
      localStorage.removeItem(KEY);
      localStorage.setItem(OFF_KEY, "1");
    }
    // A persisted choice can now be read across tabs; the fallback is
    // necessary only when the write fails.
    const saved = (localStorage.getItem(OFF_KEY) !== "1") === on;
    pageDisabled = !on && !saved;
    return saved;
  } catch { return false; }
}

export function loadHistory(): HistEntry[] {
  if (!historyEnabled()) return [];
  try {
    const raw = localStorage.getItem(KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? (parsed as HistEntry[]) : [];
  } catch {
    return [];
  }
}

export function recordTransfer(e: Omit<HistEntry, "id" | "at">): void {
  if (!historyEnabled()) return;
  try {
    const entry: HistEntry = { ...e, id: randId(), at: Date.now() };
    const next = [entry, ...loadHistory()].slice(0, HISTORY_MAX);
    localStorage.setItem(KEY, JSON.stringify(next));
  } catch {
    /* best-effort: quota / private mode */
  }
}

export function clearHistory(): void {
  try { localStorage.removeItem(KEY); } catch { /* ignore */ }
}
