// Use invented examples throughout. Automation catches recognizable shapes,
// while review must also check provenance, narrative and combinations of facts.
// Report only the location and category, never the matched content.
import { readFileSync, readdirSync } from "node:fs";
import { resolve } from "node:path";
import { expect, it } from "vitest";
import { buildArticlePages } from "./build-pages.mjs";
import { LANGS } from "./shared.mjs";

const articles = resolve(import.meta.dirname, "content/articles");
const publicDir = resolve(import.meta.dirname, "../../public");
const read = (path) => readFileSync(path, "utf8");

function risks(input) {
  const text = input.normalize("NFKC")
    .replace(/%([0-9a-f]{2})/gi, (_, hex) => String.fromCharCode(parseInt(hex, 16)))
    .replace(/&#(\d{1,5});|&#x([\da-f]{1,4});/gi, (_, dec, hex) => String.fromCharCode(dec ?? parseInt(hex, 16)))
    .replace(/&(?:sol|commat|num);/g, (v) => ({ "&sol;": "/", "&commat;": "@", "&num;": "#" })[v]);
  const found = [];
  if (/\b(?:IMG|DSCF?|PXL|VID|MVIMG|MVI)[-_ ]?\d{3,}[\w.-]*\.(?:jpe?g|heic|dng|raw|mp4|mov|png|webp)\b/i.test(text))
    found.push("camera filename");
  if (/(?:\/Volumes\/|\/Users\/(?!YOU\b)|[a-z]:\\+Users\\+|\/home\/(?!(?:you|du|vous|relayium)\b))[\p{L}\p{N}_.-]+/iu.test(text))
    found.push("personal path");
  if (/#k=[a-z0-9_-]{32,}|-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----|\bBearer [\w.-]{20,}/i.test(text))
    found.push("credential or link key");
  for (const [address, host] of text.matchAll(/[a-z0-9._%+-]+@([a-z0-9.-]+\.[a-z]{2,})\b/gi)) {
    if (address.toLowerCase() === "support@relayium.com") continue;
    if (/^(?:example\.(?:com|org|net)|[a-z0-9.-]+\.(?:example|invalid))$/i.test(host)) continue;
    found.push("non-example email");
    break;
  }
  return found;
}

it("checks tutorial sources, every translation, rendered markup and crawler text", async () => {
  const violations = [];
  const check = (location, text) => {
    for (const kind of risks(text)) violations.push({ location, kind });
  };
  const modules = [];
  for (const file of readdirSync(articles).filter((f) => f.endsWith(".mjs"))) {
    check(file, read(resolve(articles, file)));
    modules.push((await import(`./content/articles/${file.slice(0, -4)}.mjs`)).default);
  }
  const pages = buildArticlePages(modules);
  expect(modules.length).toBeGreaterThan(0);
  expect(pages).toHaveLength(modules.length * LANGS.length);
  for (const { path, html } of pages) {
    check(path, html);
    check("public/" + path, read(resolve(publicDir, path)));
  }
  for (const lang of LANGS) {
    for (const section of ["guides", "how-to", "compare"]) {
      const file = (lang === "en" ? "" : lang + "/") + section + "/index.html";
      check(file, read(resolve(publicDir, file)));
    }
  }
  for (const file of ["llms.txt", "llms-full.txt"]) check(file, read(resolve(publicDir, file)));
  for (const file of ["discovery.mjs", "content/discovery.mjs", "content/sources.mjs"])
    check(file, read(resolve(import.meta.dirname, file)));
  const { discoveryPages } = await import("./discovery.mjs");
  for (const { url, html } of discoveryPages()) {
    check(url, html);
    check("public" + url, read(resolve(publicDir, url.slice(1) + "index.html")));
  }
  expect(violations).toEqual([]);
});

it("flags synthetic counterexamples without echoing the input", () => {
  expect(risks("demo-files/alpha.txt (1024 bytes) you@example.com /home/you/")).toEqual([]);
  expect(risks("IMG_" + "0000.heic")).toEqual(["camera filename"]);
  expect(risks("%2FUsers%2Fdemo/file")).toEqual(["personal path"]);
  expect(risks("&#35;k=" + "x".repeat(43))).toEqual(["credential or link key"]);
  expect(risks("demo@example.com.test")).toEqual(["non-example email"]);
  expect(risks("demo&commat;mail.test")).toEqual(["non-example email"]);
});
