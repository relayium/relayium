import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { TTL_CHOICES } from "../../src/lib/ttl-options";
import { buildAllPages, buildSiteSitemap } from "../gen-pages.mjs";
import { discoveryPages, staticOverview, planTable } from "./discovery.mjs";
import { alternatives, sources } from "./content/sources.mjs";
import plans from "./content/plan-snapshot.json";
import times from "./content/benchmarks.json";

const read = (file: string) =>
  readFileSync(new URL("../../" + file, import.meta.url), "utf8");
const docs = buildAllPages();
describe("public discovery", () => {
  it("keeps expiry choices aligned on the web and in both references", () => {
    expect([...TTL_CHOICES]).toEqual([3600, 86400, 259200, 604800, 1209600]);
    const items = [
      read("public/llms.txt"),
      read("public/llms-full.txt"),
      docs.find((p) => p.path === "faq/index.html")!.html,
    ];
    for (const item of items) {
      for (const seconds of TTL_CHOICES) {
        expect(item).toContain(
          seconds === 3600 ? "1 hour" : String(seconds / 86400) + " day",
        );
      }
      expect(item).not.toMatch(/1\/3\/7 days/);
      expect(item).toContain("subject to the plan");
    }
    const zh = docs.find((p) => p.path === "zh/faq/index.html")!.html;
    expect(zh).toContain("1 小时、1 天、3 天、7 天或 14 天");
    expect(zh).toContain("受套餐限制");
  });
  it("keeps each crawler group out of private paths", () => {
    const groups = read("public/robots.txt")
      .trim()
      .split(/\n\n/)
      .filter((x) => x.includes("User-agent:"));
    expect(groups.join("\n")).toContain("User-agent: OAI-SearchBot");
    expect(groups.join("\n")).toContain("User-agent: GPTBot");
    for (const group of groups) {
      expect(group).toContain("Allow: /");
      for (const prefix of [
        "/me",
        "/admin",
        "/d/",
        "/account/",
        "/share-target",
        "/reset-password",
        "/magic-link",
        "/verify-email",
      ]) {
        expect(group.split("\n")).toContain("Disallow: " + prefix);
      }
    }
  });
  it("ships the home copy outside noscript and leaves private shells untouched", () => {
    const result = staticOverview(read("index.html"), "index.html");
    expect(result).toMatch(
      /<main class="discovery" id="public-overview">\s*<h1>/,
    );
    expect(result).toContain('href="/transfer-modes/"');
    const privateHtml = '<meta name="robots" content="noindex, nofollow">';
    expect(staticOverview(privateHtml, "d.html")).toBe(privateHtml);
  });
  it("checks the exact delivery surfaces and prices", () => {
    const sitemap = buildSiteSitemap();
    const fresh = discoveryPages();
    expect(fresh.length).toBe(23);
    for (const { url, html } of fresh) {
      expect(sitemap).toContain("<loc>https://relayium.com" + url + "</loc>");
      expect(html).toContain('href="https://relayium.com' + url + '"');
      expect(html).toContain('hreflang="zh-Hans"');
    }
    for (const lang of ["en", "zh"]) {
      const html = planTable(lang);
      expect(plans.map((p) => p.id)).toEqual(["free", "plus", "pro", "max"]);
      for (const plan of plans) {
        expect(html).toContain(plan.name);
        for (const price of [plan.priceMonthly, plan.priceYearly]) {
          expect(html).toContain(price ? "$" + (price / 100).toFixed(2) : "$0");
        }
      }
    }
  });
  it("preserves references and removes the stale 2 GB limit, including archives", () => {
    for (const page of docs.filter((p) =>
      /^(?:[a-z]{2}\/)?(?:compare\/wetransfer\/)?index.html$/.test(p.path),
    )) {
      expect(page.html, page.path).not.toMatch(/\b2\s?(?:GB|Go|غيغابايت)/);
    }
    for (const lang of ["", "zh/"]) {
      for (const [slug, source] of Object.entries(sources)) {
        const page = docs.find(
          (p) => p.path === lang + "compare/" + slug + "/index.html",
        )!;
        expect(page.html).toContain('href="' + source + '"');
      }
      const tools = docs.find(
        (p) => p.path === lang + "compare/alternatives/index.html",
      )!;
      for (const [, url] of alternatives)
        expect(tools.html).toContain('href="' + url + '"');
    }
  });
  it("has paired, finite, measured samples for every displayed workload", () => {
    for (const [key, values] of Object.entries(times)) {
      expect(values.length).toBeGreaterThanOrEqual(3);
      expect(values.every((v) => Number.isFinite(v) && v > 0)).toBe(true);
      expect(times).toHaveProperty(key.split("/")[0] + "/B→A");
    }
  });
});
