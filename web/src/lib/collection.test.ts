import { afterEach, expect, it, vi } from "vitest";
import { parseInvite, openInvite, prepare, size } from "./collection";
import { routeFromLocation } from "./router.svelte";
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
  expect(() => prepare(files, info)).toThrow(UploadError);
  expect(() => prepare(files.slice(0,5), {...info,remaining:4})).toThrow(UploadError);
  expect(prepare(files.slice(0,5), {...info,remaining:5})).toMatchObject({plain:5, names:files.slice(0,5).map(f => f.webkitRelativePath)});
  expect(size(info.remaining)).toBe("10 MB");
  expect(size(1e9)).toBe("1 GB");
});
