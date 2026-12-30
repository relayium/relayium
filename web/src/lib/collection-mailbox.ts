export interface Mailbox {
  owner: string;
  email: string;
  bound: boolean;
  relay: boolean;
  canSend: boolean;
}

type Change = { mode: "start" | "remove"; email: string }
  | { mode: "verify"; email: string; request: string; code: string };

export async function collectionMailbox(owner: string, change?: Change) {
  // Account settings needs the owner's activation and mailbox from the same
  // snapshot. Request the smallest page only when the user opens collection.
  const url = change ? "/api/collections/mailbox" : "/api/collections?limit=1";
  const response = await fetch(url, {
    method: change ? "POST" : "GET", cache: "no-store", redirect: "error",
    credentials: "same-origin", signal: AbortSignal.timeout(30000),
    headers: change ? { "Content-Type": "application/json" } : undefined,
    body: change ? JSON.stringify({ owner, ...change }) : undefined,
  });
  if (!response.ok) throw response.status;
  const result = await response.json();
  if (change?.mode === "start") {
    if (!/^[a-f0-9]{64}$/.test(result.request)) throw 503;
    return result.request as string;
  }
  if (result.owner !== owner) throw 409;
  if (!change && result.collectionEnabled !== true) return null;
  const mailbox = change ? result : result.mailbox;
  if (mailbox?.owner !== owner || typeof mailbox.email !== "string") throw 409;
  return mailbox as Mailbox;
}
