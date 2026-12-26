// Read-only post-release comparison. Never follow links from a returned page.
import assert from "node:assert/strict";
import { JSDOM } from "jsdom";
import { SITE } from "./shared.mjs";

const routes = ["apps", "cli", "pricing", "cross-network", "offline-transfer", "device-inbox"];
const files = [
  "robots.txt", "sitemap.xml", "llms.txt", "llms-full.txt",
  "apps/macos/appcast.xml", "apps/macos/client-policy.json", "apps/android/update.json",
];

function summary(html, path) {
  const { window } = new JSDOM(html);
  try {
    const doc = window.document;
    assert.equal(doc.querySelectorAll("h1").length, 1, path);
    assert.equal(doc.querySelector('link[rel="canonical"]')?.href, SITE.origin + path, path);
    assert.match(doc.querySelector('meta[name="robots"]')?.content ?? "", /^index, follow/, path);
    return [
      doc.title, doc.querySelector('meta[name="description"]')?.content,
      doc.querySelector("main")?.textContent.trim().replace(/\s+/g, " "),
      ...Array.from(doc.querySelectorAll("link[hreflang]"), e => [e.hreflang, e.href]),
    ];
  } finally {
    window.close();
  }
}

export async function checkPublishedSite(read, request = fetch) {
  const get = path => request(SITE.origin + path, {
    credentials: "omit", redirect: "manual", signal: AbortSignal.timeout(12000),
  });
  const query = "?lang=zh";
  for (const alias of ["/apps/", "/apps/index.html", ...routes.map(r => "/" + r + ".html")]) {
    const res = await get(alias + query);
    assert.equal(res.status, 301, alias);
    const target = new URL(res.headers.get("location"), SITE.origin).href;
    const expected = alias.startsWith("/apps/") ? "/apps" : alias.slice(0, -5);
    assert.equal(target, SITE.origin + expected + query, alias);
  }
  for (const file of files) {
    const res = await get("/" + file);
    assert.equal(res.status, 200, file);
    assert.ok((await res.text()) === read(file), "Published file differs from dist: " + file);
  }
  const paths = ["/", "/zh/", "/faq/", "/zh/large-file-transfer/",
    ...routes.flatMap(r => ["/" + r, "/zh/" + r + "/"])];
  for (const path of paths) {
    const res = await get(path);
    assert.equal(res.status, 200, path);
    assert.doesNotMatch(res.headers.get("x-robots-tag") ?? "", /\b(noindex|none|nosnippet)\b/i, path);
    const file = path.slice(1) + (path.endsWith("/") ? "index.html" : ".html");
    assert.deepEqual(summary(await res.text(), path), summary(read(file), path), path);
  }
}
