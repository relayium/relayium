import { it, vi, expect } from "vitest";
import { mount, unmount, flushSync } from "svelte";
import CollectionGuest from "./CollectionGuest.svelte";
import { tokenHash } from "./collection-keys";
import { setLang } from "./i18n.svelte";
import { submit } from "./collection";

vi.mock("./collection", async importOriginal => ({
  ...await importOriginal<typeof import("./collection")>(),
  parseInvite: () => ({ fixed: false, token: "sample" }),
  openInvite: async () => ({ title: "test", remaining: 5000, files: 5, expires: 2e9 }),
  submit: vi.fn(async () => "test-reference"),
}));

it("checks the final selection and records only submitted files after a removal", async () => {
  await setLang("en");
  const a = new File(["a"], "A.txt", { lastModified: 7 });
  const b = new File(["b"], "B.txt", { lastModified: 7 });
  const key = async (files: File[]) => "collect-confirmed/" +
    await tokenHash(JSON.stringify(["sample", files.map(f => [f.name, f.size, f.lastModified])]));
  const single = await key([a]), both = await key([a, b]);
  const target = document.createElement("div");
  document.body.append(target);
  sessionStorage.setItem(single, String(Date.now()));
  const guest = mount(CollectionGuest, { target });
  const primary = () => target.querySelector<HTMLButtonElement>("button.primary")!;
  try {
    await vi.waitFor(() => expect(target.querySelector("input[type=file]")).toBeTruthy());
    const input = target.querySelector("input[type=file]")!;
    Object.defineProperty(input, "files", { value: [a, b] });
    input.dispatchEvent(new Event("change", { bubbles: true }));
    await vi.waitFor(() => expect(primary()?.disabled).toBe(false));
    const buttons = target.querySelectorAll<HTMLButtonElement>("li button");
    expect(buttons[0].getAttribute("aria-label")).toContain("A.txt");
    expect(buttons[1].getAttribute("aria-label")).toContain("B.txt");
    buttons[1].click();
    flushSync();
    expect(primary().disabled).toBe(true);
    await vi.waitFor(() => expect(target.textContent).toContain("A similar selection"));
    expect([...target.querySelectorAll("li bdi")].map(n => n.textContent)).toEqual(["A.txt"]);
    expect(primary().disabled).toBe(true);
    target.querySelector<HTMLInputElement>("label.check input")!.click();
    flushSync();
    primary().click();
    await vi.waitFor(() => expect(target.textContent).toContain("Files submitted"));
    expect(vi.mocked(submit).mock.calls[0][3].map(p => p.file.name)).toEqual(["A.txt"]);
    expect(sessionStorage.getItem(both)).toBeNull();
  } finally {
    await unmount(guest);
    target.remove();
    sessionStorage.removeItem(single);
  }
});
