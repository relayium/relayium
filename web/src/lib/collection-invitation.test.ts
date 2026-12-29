import { expect, it } from "vitest";
import { namedAddress, parseInvite } from "./collection";
import { generateCollectionCode, validPersonalPassword, invitationIntro, invitationText, validCollectionPassword } from "./collection-invitation";

it("puts a verified email in a fragment and prompts for a fixed-address PIN", () => {
  const email = "files+photos@example.test";
  const url = new URL(namedAddress(email));
  expect(url.pathname + url.search).toBe("/receive");
  expect(url.hash).toBe("#files%2Bphotos@example.test");
  expect(parseInvite(url.pathname, url.hash)).toEqual({token: "email:" + email, fixed: true, key: ""});
  for (const bad of ["#guest@", "#guest@example.test?pin=123456", "#guest@@example.test", "#%@example.test"]) {
    expect(() => parseInvite("/receive",bad)).toThrow();
  }
});

it("appends one URL and only the credential explicitly selected", () => {
  for (const zh of [true,false]) {
    const intro = invitationIntro(zh), url = "https://example.invalid/receive#files@example.test";
    const plain = invitationText(intro,url,zh,"none",true,"842173");
    expect(plain).toBe(intro+"\n"+url);
    for (const kind of ["password","pin"] as const) {
      const separate = invitationText(intro,url,zh,kind,false,"842173");
      expect(separate).toContain(url);
      expect(separate).not.toContain("842173");
      expect(invitationText("custom",url,zh,kind,true,"842173")).toContain("custom\n"+url+"\n");
      expect(invitationText("custom",url,zh,kind,true,"842173")).toMatch(/842173$/);
      expect(invitationText(intro,url,zh,kind,true,"")).toBeUndefined();
      expect(invitationText(" ",url,zh,kind,false,"")).toBeUndefined();
    }
    expect(invitationText(intro,url,zh,"pin",true,"abcdef")).toBeUndefined();
  }
  expect(validCollectionPassword("照片")).toBe(true);
  expect(validCollectionPassword("字".repeat(25))).toBe(false);
});

it("generates and validates six ASCII digits without dropping leading zeroes", () => {
  expect(validPersonalPassword("000006")).toBe(true);
  for (const bad of ["12345","1234567","12AB56","１２３４５６","12345 "]) {
    expect(validPersonalPassword(bad)).toBe(false);
  }
  const value = generateCollectionCode("123456", "000006");
  expect(validPersonalPassword(value)).toBe(true);
  expect(["123456","000006"]).not.toContain(value);
});
