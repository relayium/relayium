import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { checkLocal, checkAssets, checkSite } from "./check-cli-release.mjs";
import { RELEASES } from "./pages/content/releases.mjs";

const tag = RELEASES[0].version;
const read = path => readFileSync(`public/${path}`, "utf8");

describe("CLI publication audit", () => {
  it("checks the committed pages without regenerating them, even in a tagless clone", () => {
    expect(checkLocal(tag)).toBeGreaterThan(400);
    expect(() => checkLocal("v999.999.999")).toThrow(/release history/);
  });
  it("never silently succeeds from a symlinked workspace", () => {
    const dir = mkdtempSync(join(tmpdir(), "cli-audit-"));
    try {
      const alias = join(dir, "scripts");
      symlinkSync(resolve("scripts"), alias, "junction");
      const r = spawnSync(process.execPath, [join(alias, "check-cli-release.mjs"), "v999.999.999"], { encoding: "utf8" });
      expect(r.status).toBe(1);
      expect(r.stderr).toContain("release history begins at");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
  it.each([
    ["llms.txt", /published CLI/g],
    ["install.sh", /releases\/latest/g],
    ["zh/guides/push-to-cloud-pull-on-another-computer/index.html", /回下载校验/g],
    ["guides/push-to-cloud-pull-on-another-computer/index.html", /--ttl 1d/g],
    ["fr/releases/index.html", /releases\/tag/g],
    ["sitemap.xml", /lastmod/g],
  ])("detects a stale %s", (path, pattern) => {
    expect(() => checkLocal(tag, p => p === path ? read(p).replace(pattern, "stale") : read(p))).toThrow(path.replace("sitemap.xml", "sitemap"));
  });

  it("checks both live locales independently and refuses an HTTP 200 fallback", async () => {
    const site = stale => async url => {
      const path = new URL(url).pathname.slice(1).replace(/\/$/, "/index.html");
      return new Response(path === stale ? "<html>fallback</html>" : read(path));
    };
    await expect(checkSite(tag, site())).resolves.toBe(6);
    await expect(checkSite(tag, site("zh/releases/index.html"))).rejects.toThrow("zh/releases/index.html");
    const changed = async url => {
      const response = await site()(url);
      if (!url.endsWith("/releases/")) return response;
      return new Response((await response.text()).replace("/tag/" + RELEASES[1].version, "/tag/" + tag));
    };
    await expect(checkSite(tag, changed)).rejects.toThrow("stale release history");
  });

  const base = "https://github.com/relayium/relayium/releases";
  const names = ["checksums.txt", "checksums.txt.sig", "relayium_windows_amd64.zip", "relayium_windows_arm64.zip",
    "relayium_darwin_amd64.tar.gz", "relayium_darwin_arm64.tar.gz", "relayium_linux_amd64.tar.gz", "relayium_linux_arm64.tar.gz"];
  const publicRelease = fault => async (input, options) => {
    const url = String(input);
    expect(options.redirect).toBe("manual");
    if (url === "https://api.github.com/repos/relayium/relayium/releases/latest") {
      return Response.json({
        tag_name: fault === "wrong tag" ? "v0.0.1" : tag, html_url: `${base}/tag/${tag}`,
        prerelease: fault === "preview", draft: false,
        assets: names.filter(n => fault !== "no signature" || !n.endsWith(".sig")).map(name => ({
          name, state: "uploaded", size: 123, browser_download_url: `${base}/download/${tag}/${name}`,
        })),
      });
    }
    expect(options.method).toBe("HEAD");
    if (url.startsWith(base + "/latest/download/")) {
      return Response.redirect(url.replace("latest/download", "download/" + (fault === "old installer" ? "v0.0.1" : tag)), 302);
    }
    if (url.startsWith(base + "/download/")) {
      return Response.redirect(fault === "foreign host" ? "https://other.invalid/private" :
        "https://release-assets.githubusercontent.com/example?private", 302);
    }
    expect(new URL(url).hostname).toBe("release-assets.githubusercontent.com");
    return new Response(null, { headers: { "content-length": fault === "wrong size" ? "10" : "123" } });
  };
  it("checks all six installers, the checksum list and its signature", async () => {
    await expect(checkAssets(tag, publicRelease())).resolves.toBe(8);
  });
  it.each(["once", "persistent", "other error", "HTTP error", "GET"])(
    "keeps the original deadline and only retries a dropped HEAD once (%s)", async fault => {
      const normal = publicRelease();
      const calls = [];
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      try {
        const check = checkAssets(tag, async (url, options) => {
          const target = fault === "GET" ? options.method === "GET" : String(url) === base + "/latest/download/checksums.txt";
          if (target) {
            calls.push(options);
            if (fault === "HTTP error") return new Response(null, { status: 503 });
            if (fault !== "once" || calls.length === 1) {
              throw new TypeError("private URL", { cause: { code: fault === "other error" ? "CERT_ERROR" : "UND_ERR_SOCKET" } });
            }
          }
          return normal(url, options);
        });
        if (fault === "once") await expect(check).resolves.toBe(8);
        else await expect(check).rejects.toThrow();
        const retried = fault === "once" || fault === "persistent";
        expect(calls).toHaveLength(retried ? 2 : 1);
        expect(warn).toHaveBeenCalledTimes(retried ? 1 : 0);
        if (retried) {
          expect(calls[1].signal).toBe(calls[0].signal);
          expect(calls[1]).toMatchObject({ method: "HEAD", redirect: "manual" });
          expect(warn).toHaveBeenCalledWith("The HEAD connection closed during the download check. Retrying once within the original timeout.");
        }
      } finally {
        warn.mockRestore();
      }
    },
  );
  it.each(["wrong tag", "preview", "no signature", "old installer", "foreign host", "wrong size"])(
    "refuses %s", async fault => {
      await expect(checkAssets(tag, publicRelease(fault))).rejects.toThrow(/release mismatch|asset|installer|size mismatch/);
    },
  );
});
