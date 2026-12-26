import { describe, expect, it } from "vitest";
import { checkPublishedSite } from "./published-site.mjs";

const origin = "https://relayium.com";
function local(file) {
  if (!file.endsWith(".html")) return "expected " + file;
  const url = origin + "/" + file.replace(/index\.html$|\.html$/, "");
  return '<meta name="robots" content="index, follow"><link rel="canonical" href="' +
    url + '"><main><h1>Public</h1>Text</main>';
}
function fake(broken) {
  return async (url, options) => {
    expect(options.redirect).toBe("manual");
    expect(options.credentials).toBe("omit");
    const { pathname, search } = new URL(url);
    expect(new URL(url).origin).toBe(origin);
    if (search) {
      const path = pathname.replace(/\/(index\.html)?$|\.html$/, "");
      return { status: 301, headers: new Headers({ location: path + (broken === "query" ? "" : search) }) };
    }
    const file = pathname.slice(1) + (pathname.endsWith("/") ? "index.html" : pathname.includes(".") ? "" : ".html");
    const body = local(file);
    return {status: 200, headers: new Headers(broken === "blocked" ? {"x-robots-tag":"noindex"} : {}),
      text: async () => broken === file ? "stale" : body};
  };
}
describe("public rollout check", () => {
  it("allows only expected single-hop redirects and current public documents", async () => {
    await checkPublishedSite(local, fake());
  });
  it.each(["query", "blocked", "llms.txt", "apps/macos/appcast.xml", "zh/pricing/index.html"])(
    "notices drift in %s", async (path) => {
      await expect(checkPublishedSite(local, fake(path))).rejects.toThrow();
    },
  );
});
