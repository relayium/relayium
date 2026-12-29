import { afterEach, expect, it, vi } from "vitest";
import { markReceipts, type Receipt, dashboard, parseInvite, openInvite, prepare, selectionSize, size } from "./collection";
import { routeFromLocation } from "./router.svelte";
import { pickedFromInput } from "./drag";
import { UploadError } from "./stored-file";

afterEach(() => vi.unstubAllGlobals());
const token = "ab".repeat(32);
const publicKey = "k".repeat(43);
const info = { title: "Project", publicKey, description: "", remaining: 10_000_000, files: 5, expires: 1 };

it("keeps the permanent address, guest link and owner dashboard separate", () => {
  const path = "/receive/" + token.slice(0, 32);
  const fragment = "#v1." + token + "." + publicKey;
  expect(routeFromLocation("/collect", "")).toBe("collect");
  expect(routeFromLocation(path, "")).toBe("receive");
  expect(routeFromLocation("/receive", fragment)).toBe("receive");
  expect(parseInvite(path, "")).toEqual({ token: token.slice(0, 32), fixed: true, key: "" });
  expect(parseInvite("/receive", fragment)).toEqual({ token, fixed: false, key: publicKey });
  for (const bad of ["/receive/name@example.com", path + "/secret", "/collect", "/device-inbox"]) {
    expect(() => parseInvite(bad, fragment)).toThrow(UploadError);
  }
  for (const bad of ["", "#PIN=123456", fragment + "/suffix"]) {
    expect(() => parseInvite("/receive", bad)).toThrow(UploadError);
  }
});

it("opens without cookies or URL credentials and refuses a different recipient key", async () => {
  const fetch = vi.fn(async () => Response.json(info));
  vi.stubGlobal("fetch", fetch);
  await expect(openInvite(token, "123456", publicKey)).resolves.toEqual(info);
  expect(fetch).toHaveBeenCalledWith("/api/collect/open", expect.objectContaining({
    method: "POST", credentials: "omit", redirect: "error", body: JSON.stringify({token, password:"123456"}),
  }));
  await expect(openInvite(token, "123456", "a".repeat(43))).rejects.toThrow(UploadError);
});

it("counts each file in a folder and all bytes before sending anything", () => {
  const files = Array.from({ length: 6 }, (_, i) => {
    const f = new File(["a"], i + ".txt");
    Object.defineProperty(f, "webkitRelativePath", { value: "items/" + f.name });
    return f;
  });
  const picked = pickedFromInput(files);
  expect(() => prepare(picked, info)).toThrow(UploadError);
  expect(() => prepare(picked.slice(0,5), {...info,remaining:4})).toThrow(UploadError);
  expect(prepare(picked.slice(0,5), {...info,remaining:5})).toMatchObject({plain:5, names:files.slice(0,5).map(f => f.webkitRelativePath)});
  expect(size(info.remaining)).toBe("10 MB");
  expect(size(1e9)).toBe("1 GB");
});

it("uses a private validator on refresh and treats a 304 as unchanged", async () => {
  const fetch = vi.fn()
    .mockResolvedValueOnce(Response.json({owner: "me"}, { headers: { ETag: 'W/"snapshot"' } }))
    .mockResolvedValueOnce(new Response(null, { status: 304 }))
    .mockResolvedValueOnce(new Response(null, { status: 401 }));
  vi.stubGlobal("fetch", fetch);
  const previous = await dashboard();
  expect(previous?.data.owner).toBe("me");
  await expect(dashboard(previous?.tag)).resolves.toBeUndefined();
  expect(fetch).toHaveBeenLastCalledWith("/api/collections", expect.objectContaining({
    credentials: "same-origin", cache: "no-store", headers: { "If-None-Match": 'W/"snapshot"' },
  }));
  await expect(dashboard(previous?.tag)).rejects.toMatchObject({ status: 401 });
});

it.each(["busy", "full"])("distinguishes a %s invitation from throttling", async reason => {
  vi.stubGlobal("fetch", async () => Response.json({reason}, { status: 429 }));
  await expect(openInvite(token, "", publicKey)).rejects.toMatchObject({ status: 429, reason });
});

it("includes encryption overhead for every nonempty file at the wire limit", () => {
  const picked = pickedFromInput([new File(["a"], "a"), new File(["b"], "b")]);
  expect(selectionSize(picked)).toEqual({plain: 2, wire: 42});
  expect(() => prepare(picked, { ...info, maxWire: 41 })).toThrow(UploadError);
  expect(prepare(picked, { ...info, maxWire: 42 }).plain).toBe(2);
});

it("reports the acknowledged prefix when the second batch of marks fails", async () => {
  const api = vi.fn().mockResolvedValueOnce(new Response(null,{status:204}))
    .mockResolvedValueOnce(new Response(null,{status:409}));
  vi.stubGlobal("fetch",api);
  const receipts = Array.from({length:101},(_,i)=>({fileId:i.toString(16).padStart(32,"0")} as Receipt));
  await expect(markReceipts(receipts,"done")).rejects.toMatchObject({confirmed:100,total:101});
  expect(api).toHaveBeenCalledTimes(2);
});
