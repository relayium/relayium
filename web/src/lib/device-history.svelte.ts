import { enableSavedHistory, eraseSavedHistory, persistRecord, restoreSavedHistory } from "./device-history-store";

export interface DeviceHistoryRecord {
  id: string;
  peer: string;
  device: string;
  at: number;
  fields: string[];
}

// The currently signed-in account owns the in-memory list. Query strings never leave this tab.
let owner = "";
let records = $state<DeviceHistoryRecord[]>([]);
let generation = 0;
let storage = $state({ enabled: false, busy: false, failed: false });
export function historyStorage() { return storage; }

async function restore(account: string, epoch: number) {
  try {
    const saved = await restoreSavedHistory(account);
    if (epoch !== generation) return;
    const combined = new Map(saved.records.map(row => [row.id, row]));
    for (const row of records) combined.set(row.id, row);
    records = [...combined.values()].sort((a, b) => b.at - a.at);
    storage = { enabled: saved.enabled, busy: false, failed: saved.failed };
  } catch {
    if (epoch === generation) storage = { enabled: false, busy: false, failed: true };
  }
}

export async function changeSavedHistory(account: string, enabled: boolean) {
  if (!account || owner !== account || storage.busy) return;
  const epoch = ++generation;
  storage = { ...storage, busy: true, failed: false };
  try {
    if (enabled) await enableSavedHistory(account);
    else await eraseSavedHistory(account);
    if (epoch !== generation) return;
    if (!enabled) records = [];
    await restore(account, epoch);
  } catch {
    if (epoch === generation) storage = { ...storage, busy: false, failed: true };
  }
}

export function setHistoryAccount(id: string) {
  if (owner === id) return;
  owner = id;
  records = [];
  const epoch = ++generation;
  storage = { enabled: false, busy: !!id, failed: false };
  if (id) void restore(id, epoch);
}

export function deviceRecords(id: string): readonly DeviceHistoryRecord[] {
  return owner === id ? records : [];
}

export function recordDeviceSend(account: string, record: DeviceHistoryRecord) {
  if (!account || account !== owner || records.some(item => item.id === record.id)) return;
  records = [record, ...records];
  const epoch = generation;
  if (storage.enabled || storage.busy) void persistRecord(account, record).then(stored => {
    // Another tab may have switched storage off or replaced its generation.
    // Keep this tab's temporary row, but read the actual preference again.
    if (!stored && epoch === generation && storage.enabled && !storage.busy) {
      storage = { ...storage, busy: true };
      void restore(account, ++generation);
    }
  }).catch(() => {
    if (epoch === generation) storage = { ...storage, failed: true };
  });
}

export function matchRecord(item: DeviceHistoryRecord, query: string, name: string): string | null {
  const term = query.trim().toLocaleLowerCase();
  if (!term) return null;
  const field = item.fields.find(s => s.toLocaleLowerCase().includes(term));
  if (!field && ![name, item.device].some(s => s.toLocaleLowerCase().includes(term))) return null;
  const text = field ?? item.fields[0] ?? "";
  const start = Math.max(0, text.toLocaleLowerCase().indexOf(term) - 24);
  return (start ? "…" : "") + text.slice(start, start + 100);
}
