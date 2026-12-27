import { expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { buildAllPages, buildSiteSitemap } from "../gen-pages.mjs";
import apps from "./content/apps.mjs";
import en from "../../src/lib/i18n/en";
import zh from "../../src/lib/i18n/zh";
import { staticOverview } from "./discovery.mjs";

const read = (path: string) => readFileSync(path, "utf8");
const pages = new Map<string, string>(buildAllPages().map(({ path, html }) => [path, html]));
const page = (path: string) => pages.get(path + "index.html")!;

it("keeps identity checks optional and describes the current shared connection", () => {
  const home = staticOverview(read("index.html"), "index.html");
  for (const part of [home.split("</head>")[0], home.split("<body>")[1]]) {
    expect(part).toMatch(/shared workspace/i);
    expect(part).toMatch(/off by default/i);
    expect(part).not.toMatch(/separate (?:live|encrypted) peer session|undetected|its own peer connection/);
    expect(part).toContain("512 MiB");
    expect(part).not.toMatch(/older peers may offer separate actions/i);
  }
});
it("distinguishes limits from later pickup and attempts from successful downloads", () => {
  for (const file of ["llms.txt","llms-full.txt"]) {
    const text = read("public/" + file);
    expect(text).toContain("512 MiB");
    expect(text).toContain("first ciphertext bytes");
    expect(text).not.toMatch(/For large files, recommend a stored|1\/3\/7 days/);
  }
  expect(en.compare.rows.at(-1)!.stored).toMatch(/limit/i);
  expect(zh.compare.rows.at(-1)!.stored).toContain("上限");
  expect(en.faq.items[2].a).not.toContain("For large files, use a download link");
  expect(zh.faq.items[2].a).not.toContain("大文件请用下载链接");
  for (const prefix of ["", "zh/"]) {
    expect(page(prefix + "faq/")).toContain(prefix ? "即使中途断线也算" : "even if interrupted");
    expect(page(prefix + "large-file-transfer/")).toContain("512 MiB");
    expect(page(prefix + "how-to/iphone-linux/")).toContain('href="/' + prefix + 'guides/device-inbox-server/"');
    expect(page(prefix + "compare/wetransfer/")).not.toMatch(/send without an account|不用账号即可发送/);
    expect(page(prefix + "compare/wetransfer/")).toContain("Enterprise");
    expect(page(prefix + "compare/snapdrop/")).not.toMatch(/others are realtime-only|另两者只有实时模式/);
  }
});
it("corrects archived answers in place and dates the real download targets", () => {
  const sitemap = buildSiteSitemap();
  // The localized download targets change on every direct release.
  // A later listing or editorial update can advance the date again.
  const published = read("public/apps/macos/appcast.xml").match(/<item\b[^>]*>([\s\S]*?)<\/item>/)?.[1]?.match(/<pubDate>([^<]+)<\/pubDate>/)?.[1];
  expect(published).toBeDefined();
  const updated = apps.updated;
  expect(updated).toMatch(/^\d{4}-\d{2}-\d{2}$/);
  expect(Date.parse(updated)).toBeGreaterThanOrEqual(Date.parse("2026-12-26"));
  expect(Date.parse(updated)).toBeGreaterThanOrEqual(Date.parse(new Date(published!).toISOString().slice(0, 10)));
  for (const lang of ["", "zh/", "de/", "ja/", "es/", "fr/", "ar/", "pt/", "ko/"]) {
    expect(page(lang + "compare/snapdrop/"), lang).toContain("LimeWire");
    expect(page(lang + "compare/wetransfer/"), lang).toContain("Enterprise");
    expect(sitemap).toContain("relayium.com/" + lang + (lang ? "apps/" : "apps") + "</loc>\n    <lastmod>" + updated + "</lastmod>");
    if (lang) expect(page(lang + "apps/"), lang).toContain("App Store");
  }
});

it("does not append a second brand name to an already branded page title", () => {
  const repeated = [];
  for (const [path, html] of pages) {
    const title = html.match(/<title>([^<]+)<\/title>/)?.[1] ?? "";
    if (/relayium.* · Relayium$/i.test(title)) repeated.push(path);
  }
  expect(repeated).toEqual([]);
});
