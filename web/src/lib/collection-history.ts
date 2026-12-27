import type { Receipt } from "./collection";

type Handled = "local" | "browser";
type RecordValue = { mode: Handled; expires: number };
const slot = (owner: string) => "collect-receipts:v1:" + owner;

// Do not persist names, keys, message contents, URLs or submission tokens.
// Only a real local commit (or explicit confirmation) counts as saved.
function retained(owner: string) {
  const valid: Record<string,RecordValue> = Object.create(null);
  try {
    const parsed = JSON.parse(localStorage.getItem(slot(owner)) ?? "{}") as Record<string,RecordValue>;
    for (const [id,value] of Object.entries(parsed)) {
      if (/^[a-f0-9]{32}$/.test(id) && (value?.mode === "local" || value?.mode === "browser") &&
          Number.isSafeInteger(value.expires) && value.expires > Date.now()/1000) valid[id] = value;
    }
  } catch { /* Private storage may be disabled. */ }
  return valid;
}

export function savedHere(owner: string) {
  const rows = retained(owner);
  try { localStorage.setItem(slot(owner),JSON.stringify(rows)); } catch { /* in memory only */ }
  return Object.fromEntries(Object.entries(rows).map(([id,v]) => [id,v.mode]));
}

export function remember(owner: string, entry: Receipt, mode?: Handled) {
  const rows = retained(owner);
  if (mode) rows[entry.fileId] = {mode,expires:entry.fileExpires};
  else delete rows[entry.fileId];
  try { localStorage.setItem(slot(owner),JSON.stringify(rows)); } catch { /* in memory only */ }
}
