// Offline audit of the final Vite output. No requests to private routes.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "jsdom";
import { FROZEN_LANGS, SITE } from "./pages/shared.mjs";
import snapshot from "./pages/content/plan-snapshot.json" with { type: "json" };

const read = (name) =>
  readFileSync(new URL("../dist/" + name, import.meta.url), "utf8");
const urls = new Set();
for (const [, href] of read("sitemap.xml").matchAll(/<loc>([^<]+)<\/loc>/g)) {
  const { pathname } = new URL(href);
  assert.equal(href, SITE.origin + pathname);
  assert.ok(!urls.has(pathname), "Duplicate sitemap entry " + href);
  urls.add(pathname);
}
assert.ok(urls.has("/"), "Missing homepage");
const nodes = new Map();
const titles = new Set(),
  descriptions = new Set();
for (const path of urls) {
  const page = read(
    path.slice(1) + (path.endsWith("/") ? "index.html" : ".html"),
  );
  const isArchived = FROZEN_LANGS.includes(path.split("/")[1]);
  const dom = new JSDOM(page, {
    url: SITE.origin + path,
    runScripts: "outside-only",
  });
  const doc = dom.window.document;
  const one = (selector) => {
    const list = doc.querySelectorAll(selector);
    assert.equal(list.length, 1, path + " " + selector);
    return list[0];
  };
  assert.equal(one('link[rel="canonical"]').href, SITE.origin + path, path);
  assert.match(one('meta[name="robots"]').content, /^index, follow/);
  assert.ok(one("h1").textContent.trim());
  for (const [value, used] of [
    [doc.title, titles],
    [one('meta[name="description"]').content, descriptions],
  ]) {
    assert.ok(
      value.trim() && !used.has(value),
      path + " duplicate/empty field: " + value,
    );
    used.add(value);
  }
  for (const el of doc.querySelectorAll('script[type="application/ld+json"]'))
    JSON.parse(el.textContent);
  const alternates = Object.fromEntries(
    [...doc.querySelectorAll('link[rel="alternate"][hreflang]')].map((e) => [
      e.hreflang,
      e.href,
    ]),
  );
  if (!isArchived) {
    assert.deepEqual(
      Object.keys(alternates).sort(),
      ["en", "x-default", "zh-Hans"],
      path,
    );
    assert.equal(alternates.en, alternates["x-default"]);
    assert.equal(
      alternates[path.startsWith("/zh/") ? "zh-Hans" : "en"],
      SITE.origin + path,
    );
    assert.ok(doc.querySelector("main h1"));
    if (!path.endsWith("/") || path === "/")
      assert.ok(doc.querySelector("#public-overview h1"));
    const links = new Set(
      [...doc.querySelectorAll("a[href]")]
        .map((a) => new URL(a.href))
        .filter((u) => u.origin === SITE.origin)
        .map((u) => u.pathname),
    );
    for (const link of links)
      assert.ok(
        urls.has(link) || ["/me", "/llms.txt", "/llms-full.txt"].includes(link),
        path + " -> " + link,
      );
    nodes.set(path, { links, alternates });
  } else assert.equal(Object.keys(alternates).length, 0, path);
  dom.window.close();
}
const reachable = new Set(["/"]);
for (const path of reachable) {
  const page = nodes.get(path);
  for (const target of Object.values(page.alternates))
    assert.deepEqual(
      nodes.get(new URL(target).pathname)?.alternates,
      page.alternates,
      path,
    );
  for (const next of page.links) if (nodes.has(next)) reachable.add(next);
}
assert.deepEqual(
  [...nodes.keys()].filter((k) => !reachable.has(k)),
  [],
);
for (const file of [
  "me",
  "d",
  "magic-link",
  "reset-password",
  "verify-email",
  "share-target",
  "account/delete/confirm",
  "account/reactivate",
]) {
  const html = read(file + ".html");
  assert.match(html, /content="noindex, nofollow"/);
  assert.doesNotMatch(html, /id="public-overview"|rel="canonical"/);
}
console.log(
  urls.size +
    " unique pages, " +
    reachable.size +
    " maintained pages reachable. Private shells excluded.",
);
if (process.argv.includes("--live-plans")) {
  const res = await fetch(SITE.origin + "/api/plans", {
    redirect: "error",
    signal: AbortSignal.timeout(12000),
  });
  assert.ok(res.ok);
  const rows = await res.json();
  assert.deepEqual(
    rows.map((row) =>
      Object.fromEntries(Object.keys(snapshot[0]).map((k) => [k, row[k]])),
    ),
    snapshot,
    "Plan snapshot differs from the live public catalog. Recheck before deployment.",
  );
  const config = await fetch(SITE.origin + "/api/config", {
    redirect: "error", signal: AbortSignal.timeout(12000),
  });
  assert.ok(config.ok);
  const { maxFileSize } = await config.json();
  assert.equal(maxFileSize, 512 * 1024 ** 2, "Hosted cap changed. Review both languages and both AI references.");
  for (const file of ["index.html","zh/index.html","large-file-transfer/index.html","zh/large-file-transfer/index.html","llms.txt","llms-full.txt"])
    assert.ok(read(file).includes(maxFileSize / 1024 ** 2 + " MiB"), file);
  console.log("Live plan fields and public upload cap match.");
}
if (process.argv.includes("--live-site")) {
  const { checkPublishedSite } = await import("./pages/published-site.mjs");
  await checkPublishedSite(read);
  console.log("Published aliases, update files, search references and public page sample match.");
}
