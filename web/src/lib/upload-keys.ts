import { forgetShare } from "./upload-recovery";
// New keys are tab-memory only unless explicitly remembered. Each persisted
// key is its own record, so simultaneous tabs never replace one another's maps.
// Legacy keys have no owner metadata. Only look them up by an id in the
// authenticated owner's file list, never delete them on list refresh.
const PREFIX = "relayium.uploadKeys.v2.";
const MAX_AGE = 7 * 86400;
const transient = new Map<string, { key: string; expires: number }>();
function slot(owner: string, id: string) {
  return PREFIX + JSON.stringify([owner, id]);
}

function sweepKeys(all: boolean) {
  try {
    for (let i = localStorage.length - 1; i >= 0; i--) {
      const name = localStorage.key(i);
      if (!name?.startsWith(PREFIX)) continue;
      if (all) { localStorage.removeItem(name); continue; }
      try {
        const expires = JSON.parse(localStorage.getItem(name) ?? "null")?.expires;
        if (Number.isSafeInteger(expires) && expires > 0 && expires <= Date.now() / 1000) localStorage.removeItem(name);
      } catch { /* an unreadable record is not proof of expiry */ }
    }
  } catch { /* blocked local storage */ }
}
sweepKeys(false);

export function saveShareKey(owner: string, id: string, key: string, expiresAt: number, remember: boolean): boolean {
  if (!owner || !id || !key) return false;
  const name = slot(owner, id);
  const limit = Math.floor(Date.now() / 1000) + MAX_AGE;
  const expires = expiresAt > 0 ? Math.min(expiresAt, limit) : limit;
  transient.set(name, { key, expires });
  if (!remember) return false;
  try {
    localStorage.setItem(name, JSON.stringify({ key, expires }));
    transient.delete(name);
    return true;
  } catch { return false; }
}

export function shareKey(owner: string, id: string): string | undefined {
  if (!owner || !id) return;
  const name = slot(owner, id);
  try {
    const record = JSON.parse(localStorage.getItem(name) ?? "null");
    if (record && Number.isSafeInteger(record.expires)) {
      if (record.expires <= Date.now() / 1000) {
        localStorage.removeItem(name);
        transient.delete(name);
        return;
      }
      if (typeof record.key === "string") return record.key;
    }
  } catch { /* in-memory fallback */ }
  const memory = transient.get(name);
  if (memory && memory.expires > Date.now() / 1000) return memory.key;
  transient.delete(name);
  return uploadKey(id);
}

export function removeShareKey(owner: string, id: string) {
  const name = slot(owner, id);
  transient.delete(name);
  try { localStorage.removeItem(name); } catch { /* storage unavailable */ }
  forgetUploadKey(id);
}

const STORAGE_KEY = "relayium.uploadKeys.v1";
const CORRUPT_BACKUP_KEY = STORAGE_KEY + ".corrupt";

// Compatibility only. Never replace an unreadable legacy map or write new
// keys into it. Leave any damaged entries untouched for manual recovery.
function legacyMap(): Record<string, unknown> | undefined {
  try {
    const data = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "null");
    if (data && typeof data === "object" && !Array.isArray(data)) return data;
  } catch { /* preserve the original */ }
}

export function uploadKey(id: string): string | undefined {
  const map = legacyMap();
  const value = map && Object.hasOwn(map, id) ? map[id] : null;
  if (typeof value === "string" && value) return value;
}

function forgetUploadKey(id: string) {
  const map = legacyMap();
  if (!map || !Object.hasOwn(map, id)) return;
  delete map[id];
  try { localStorage.setItem(STORAGE_KEY, JSON.stringify(map)); } catch { /* blocked */ }
}

/**
 * 清空本浏览器保存的全部上传密钥。登出时调用。
 *
 * 每条 id→key 都是一份**完整的能力凭证**：`/d/<id>#k=<key>` 不需要任何会话就能下载。
 * 登出却把它们留在 localStorage 里，等于"退出登录"只退了 UI，实际的文件访问权仍然
 * 躺在这台机器上——共用电脑、二手设备、借人一用的场景下，下一个用户拿到的是你所有
 * 未过期上传的完整链接。
 */
export function forgetAllUploadKeys(): void {
  transient.clear();
  sweepKeys(true);
  try { forgetShare(); } catch { /* continue clearing completed keys */ }
  try {
    localStorage.removeItem(STORAGE_KEY);
    localStorage.removeItem(CORRUPT_BACKUP_KEY);
  } catch {
    /* storage disabled — nothing was persisted either */
  }
}
