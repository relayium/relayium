// Run after npm run build. Local preview, isolated browser and public plan fixture.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "jsdom";
import { launchBrowser, newTab, startPreview } from "./harness.mjs";
import { apiFixtureScript } from "./a11y-fixtures.mjs";
import plans from "../scripts/pages/content/plan-snapshot.json" with { type: "json" };

const port = 4279;
const preview = await startPreview({ port });
try {
  const { browser, close } = await launchBrowser({ debugPort: 9497 });
  try {
    for (const path of [
      "/zh/",
      "/faq/",
      "/zh/large-file-transfer/",
      "/guides/bring-your-own-node/",
      "/zh/guides/bring-your-own-node/",
      "/zh/pricing/",
      "/zh/device-inbox/",
      "/benchmarks/",
      "/transfer-modes/",
      "/zh/compare/alternatives/",
      "/about/",
      "/zh/cli/",
      "/",
      "/pricing",
      "/apps",
      "/cli",
      "/device-inbox",
      "/cross-network",
      "/offline-transfer",
    ]) {
      const tab = await newTab(
        browser,
        "http://127.0.0.1:" + port + path,
        apiFixtureScript({ "/api/plans": plans }),
      );
      const shell = path === "/" || !path.endsWith("/");
      await tab.waitFor(
        shell
          ? 'document.querySelector("#app h1") && !document.querySelector("#public-overview")'
          : 'document.querySelector("main h1")',
        path,
        12000,
      );
      if (path === "/pricing")
        await tab.waitFor(
          'document.body.innerText.includes("Plus")',
          "price table",
          5000,
        );
      const file = path.slice(1) + (path.endsWith("/") ? "index.html" : ".html");
      const original = new JSDOM(readFileSync(new URL("../dist/" + file, import.meta.url), "utf8"));
      const doc = original.window.document;
      const meta = await tab.evaluate(
        `[document.title, document.querySelector('meta[name="description"]')?.content]`,
      );
      assert.deepEqual(meta, [doc.title, doc.querySelector('meta[name="description"]').content], path + " metadata after rendering");
      original.window.close();
      for (const width of [390, 1280]) {
        await tab.send("Emulation.setDeviceMetricsOverride", {
          width,
          height: 820,
          deviceScaleFactor: 1,
          mobile: width < 600,
        });
        const state = await tab.evaluate(
          `(async()=>{await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));return [document.querySelectorAll('h1').length,document.documentElement.scrollWidth,document.querySelector('link[rel=canonical]')?.href,document.querySelectorAll('link[hreflang]').length]})()`,
        );
        assert.equal(state[0], 1, path);
        assert.ok(
          state[1] <= width + 1,
          path + " overflow " + state[1] + " at " + width,
        );
        // The SPA intentionally rewrites the origin for self-hosted installations.
        assert.equal(
          state[2],
          (shell ? "http://127.0.0.1:" + port : "https://relayium.com") + path,
        );
        assert.equal(state[3], 3, path);
      }
      console.log("PASS", path);
      await browser.send("Target.closeTarget", { targetId: tab.targetId });
    }
  } finally {
    await close();
  }
} finally {
  await preview.stop();
}
process.exit(0);
