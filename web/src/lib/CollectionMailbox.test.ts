import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { mount, unmount, flushSync } from "svelte";
import CollectionMailbox from "./CollectionMailbox.svelte";
import { collectionMailbox, type Mailbox } from "./collection-mailbox";
import { setLang } from "./i18n.svelte";

const empty: Mailbox = {owner: "owner", email: "", relay: false, bound: false, canSend: true};
let app: ReturnType<typeof mount> | undefined;
const target = document.createElement("div");
const button = (selector: string) => target.querySelector<HTMLButtonElement>(selector)!;
const input = () => target.querySelector<HTMLInputElement>("input")!;
function show(initial: Mailbox, loginEmail = "") {
  app = mount(CollectionMailbox, {target, props: {owner: empty.owner, initial, loginEmail}});
  flushSync();
}
function enter(value: string) {
  input().value = value;
  input().dispatchEvent(new Event("input", {bubbles: true}));
  flushSync();
}

beforeEach(async () => {
  await setLang("en");
  document.body.append(target);
});
afterEach(async () => {
  if (app) await unmount(app);
  app = undefined;
  target.remove();
  vi.unstubAllGlobals();
});

it("offers binding without a login email and accepts eight digits including a leading zero", async () => {
  const email = "team@example.test";
  const request = "a".repeat(64);
  const send = vi.fn().mockResolvedValueOnce(Response.json({request}))
    .mockResolvedValueOnce(Response.json({...empty, email, bound:true}));
  vi.stubGlobal("fetch", send);
  show(empty);
  expect(target.textContent).toContain("random link");
  button(".bind-email").click();
  flushSync();
  expect(input().value).toBe("");
  enter(email);
  button("button[type=submit]").click();
  await vi.waitFor(() => expect(input().autocomplete).toBe("one-time-code"));
  enter("1234567x");
  expect(input().checkValidity()).toBe(false);
  enter("01234567");
  expect(input().checkValidity()).toBe(true);
  button("button[type=submit]").click();
  await vi.waitFor(() => expect(button(".remove-email")).toBeTruthy());
  expect(JSON.parse(send.mock.calls[1][1].body)).toEqual({mode:"verify", owner:empty.owner, email, request, code:"01234567"});
  expect(target.textContent).toContain(email);
  expect(target.querySelector("input")).toBeNull();
});

it("offers verification for an unverified sign-in address", () => {
  show(empty,"person@example.test");
  expect(button(".bind-email").textContent).toContain("Verify email");
  button(".bind-email").click();
  flushSync();
  expect(input().value).toBe("person@example.test");
});

it("shows the private relay address and offers an alternative", () => {
  const email = "hidden@privaterelay.appleid.com";
  show({...empty, email, relay:true}, email);
  expect(target.textContent).toContain(email);
  expect(target.textContent).toContain("Apple private relay");
  button(".bind-email").click();
  flushSync();
  expect(input().value).toBe("");
});

it("does not accept a mailbox belonging to a different session", async () => {
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(Response.json({...empty, owner:"other"})));
  await expect(collectionMailbox(empty.owner)).rejects.toBe(409);
});

it.each([false, undefined, "false"])("withholds the mailbox unless activation is confirmed (%s)", async collectionEnabled => {
  const send = vi.fn().mockResolvedValue(Response.json({
    owner: empty.owner, collectionEnabled, mailbox: {...empty, email:"private@example.test"},
  }));
  vi.stubGlobal("fetch", send);
  const reviewAgreement = vi.fn();
  app = mount(CollectionMailbox, {target, props: {owner: empty.owner, reviewAgreement}});
  flushSync();
  expect(send).not.toHaveBeenCalled();
  button(".collection-entry").click();
  await vi.waitFor(() => expect(reviewAgreement).toHaveBeenCalledOnce());
  expect(target.querySelector(".mailbox, .bind-email, .remove-email")).toBeNull();
  expect(target.textContent).not.toContain("private@example.test");
});

it("rejects a mismatched mailbox inside an enabled account snapshot", async () => {
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(Response.json({
    owner: empty.owner, collectionEnabled: true, mailbox: {...empty, owner:"other"},
  })));
  await expect(collectionMailbox(empty.owner)).rejects.toBe(409);
});
