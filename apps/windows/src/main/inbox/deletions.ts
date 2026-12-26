// Deletion markers must survive late callbacks and replays, including after
// restart. Keep a small tail in the history and archive complete pages once.
// The encrypted history commits the page count *last*. An interrupted write
// can only leave an unreferenced page, overwritten on the next attempt.
import type { AccountContext } from "./account.js";
import { open, seal, type AtRestKind } from "./atrest.js";
import type { PresentationFiles } from "../features/inbox-presentation.js";

const PAGE_SIZE = 512;
type Channel = "sent" | "received";
type Document = { v?: unknown; pages?: unknown; deleted?: unknown };
function page(context: AccountContext, channel: Channel, number: number) {
  const kind: AtRestKind = `${channel}-deletions:${number}`;
  return { kind, path: `${context.directory}/${channel}-deletions-${number}.enc` };
}
function invalid(): never {
  throw new Error("inbox history: invalid deletion archive");
}

export async function loadDeleted(context: AccountContext, files: PresentationFiles, key: CryptoKey,
  channel: Channel, doc: Document, valid: (id: string) => boolean) {
  const pages = doc.v === 1 && doc.pages === undefined ? 0 : doc.pages;
  if (typeof pages !== "number" || !Number.isSafeInteger(pages) ||
      !(doc.v === 1 && pages === 0 || doc.v === 2 && pages > 0 && Array.isArray(doc.deleted))) invalid();
  const deleted = new Set<string>();
  function add(ids: unknown) {
    if (!Array.isArray(ids)) invalid();
    for (const id of ids) {
      if (typeof id !== "string" || !valid(id) || deleted.has(id)) invalid();
      deleted.add(id);
    }
  }
  for (let i = 0; i < pages; i++) {
    const { path, kind } = page(context, channel, i);
    const bytes = await files.readFile(path);
    // 512 IDs of at most 256 UTF-16 units, even with JSON escapes and base64.
    if (bytes.byteLength > 2 * 1024 * 1024) invalid();
    const raw = await open(key, context.accountKey, kind, bytes);
    const ids: unknown = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(raw));
    if (!Array.isArray(ids) || ids.length !== PAGE_SIZE) invalid();
    add(ids);
  }
  const tail = doc.deleted ?? [];
  if (!Array.isArray(tail) || tail.length > (pages ? PAGE_SIZE - 1 : 10000)) invalid();
  add(tail);
  return { deleted, pages };
}

// Callers append markers in Set insertion order under the store's serial queue.
// Never rewrite any page the last committed history already references.
export async function stageDeleted(context: AccountContext, files: PresentationFiles, key: CryptoKey,
  channel: Channel, previous: number, ids: ReadonlySet<string>) {
  const all = [...ids];
  const pages = Math.floor(all.length / PAGE_SIZE);
  if (pages < previous) invalid();
  for (let i = previous; i < pages; i++) {
    const { path, kind } = page(context, channel, i);
    const raw = new TextEncoder().encode(JSON.stringify(all.slice(i * PAGE_SIZE, (i + 1) * PAGE_SIZE)));
    await files.writeAtomic(path, await seal(key, context.accountKey, kind, raw));
  }
  return { v: pages ? 2 : 1, pages, deleted: all.slice(pages * PAGE_SIZE) };
}
