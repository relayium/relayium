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
  const response = await fetch("/api/collections/mailbox", {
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
  if (result.owner !== owner || typeof result.email !== "string") throw 409;
  return result as Mailbox;
}
