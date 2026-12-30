import { afterEach, expect, it, vi } from "vitest";
import { flushSync, mount, unmount } from "svelte";
import { setLang } from "./i18n.svelte";
import CollectionLink from "./CollectionLink.svelte";
import { namedAddress, reveal, type Link } from "./collection";

vi.mock("./collection", async original => ({
  ...await original<typeof import("./collection")>(),
  reveal: vi.fn(),
}));

const address = "team+photos@example.invalid";
const email: Link = {
  id: "a".repeat(32), title: "Upload", description: "", publicKey: "test",
  fixed: true, personal: true, aliasEmail: address, protected: true, revision: 2,
  state: "open", pinUntil: 0, invitationHash: "", pending: 0, tier: "free",
  expires: 2e9, files: 5, submissions: 5, bytes: 100000, usedCount: 0, usedBytes: 0, usedFiles: 0,
};

const target = document.createElement("div");
let instance: ReturnType<typeof mount> | undefined;
const restoreKeys = vi.fn();
function render(link: Link, allowPasswordReset = false) {
  document.body.append(target);
  instance = mount(CollectionLink, { target, props: {
    link, allowPasswordReset, owner: "local", recent: "", restoreKeys, rememberPassword: vi.fn(), forget: vi.fn(),
    busy: false, codeAvailable: true, folded: false, pinned: false, toggle: vi.fn(),
    manage: vi.fn(), change: vi.fn(), sharedFull: false, tier: "free", time: 0,
    policy: { enabled: true, links: 1, files: 5, submissions: 5, bytes: 100000,
      hours: 24, createsDay: 3, submissionsDay: 5, bytesDay: 100000, concurrent: 1 },
  }});
  flushSync();
}
afterEach(async () => {
  if (instance) await unmount(instance);
  instance = undefined;
  target.remove();
  vi.resetAllMocks();
});

for (const lang of ["zh", "en"] as const) {
  it("shows the address and explains a pending password read, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockReturnValue(new Promise(() => {}));
    render(email);
    expect(target.querySelector<HTMLTextAreaElement>(".fixed-url")?.value).toBe(namedAddress(address));
    expect(target.querySelector('[role="status"]')?.textContent).toContain(lang === "zh" ? "正在读取收件密码" : "Reading upload password");
    expect(target.querySelector(".restore-keys, .show-code, .copy-password, .copy-both")).toBeNull();
  });

  it("keeps a verified URL visible without revealing secrets in a new browser, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockRejectedValue(new Error("Unavailable"));
    render(email);
    expect(target.querySelector<HTMLTextAreaElement>(".fixed-url")?.value).toBe(namedAddress(address));
    await vi.waitFor(() => expect(target.querySelector(".restore-keys")).toBeTruthy());
    expect(target.textContent).toContain(lang === "zh" ? "此浏览器无法读取" : "unavailable in this browser");
    expect(target.querySelector(".copy-password, .change-code, .show-code, .copy-both, .invite")).toBeNull();
    target.querySelector<HTMLButtonElement>(".restore-keys")!.click();
    expect(restoreKeys).toHaveBeenCalledOnce();
  });

  it("can set a password without exposing unreadable credentials in the account inbox, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockRejectedValue(new Error("Unavailable"));
    render({ ...email, accountManaged: true }, true);
    await vi.waitFor(() => expect(target.querySelector(".change-code")).toBeTruthy());
    target.querySelector<HTMLButtonElement>(".change-code")!.click();
    flushSync();
    expect(target.querySelector<HTMLInputElement>(".code-editor input")?.value).toBe("");
    expect(target.querySelector(".copy-password, .show-code, .copy-both, .restore-keys")).toBeNull();
  });

  it("does not invent an address when the verified alias is absent, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockRejectedValue(new Error("No alias"));
    render({ ...email, aliasEmail: undefined });
    expect(target.querySelector('[role="alert"]')?.textContent).toContain(lang === "zh" ? "核对收件邮箱" : "receiving email");
    expect(target.querySelector(".fixed-url, .copy-both, .copy-password")).toBeNull();
  });

  it("offers replacement without pretending a legacy password can be read, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockResolvedValue({ url: namedAddress(address), pin: "" });
    render(email);
    await vi.waitFor(() => expect(target.querySelector(".change-code")).toBeTruthy());
    expect(target.textContent).toContain(lang === "zh" ? "设置 6 位数字密码" : "Set a 6-digit password");
    expect(target.querySelector(".show-code, .copy-password, .copy-both")).toBeNull();
  });

  it("shows a paused address without offering to share or enable a new one, " + lang, async () => {
    await setLang(lang);
    vi.mocked(reveal).mockResolvedValue({ url: namedAddress(address), pin: "038251" });
    render({ ...email, state: "paused" });
    await vi.waitFor(() => expect(target.querySelector(".show-code")).toBeTruthy());
    expect(target.textContent).not.toContain("038251");
    expect(target.querySelector(".fixed-url")).toBeTruthy();
    expect(target.querySelector(".invite, .copy-both, .code-editor")).toBeNull();
  });
}
