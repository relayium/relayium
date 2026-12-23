// Run from web/. This script only reads committed files and public endpoints.
// In particular it never regenerates stale pages before comparing them.
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { buildAllPages, buildSiteSitemap } from "./gen-pages.mjs";
import { RELEASES } from "./pages/content/releases.mjs";
import guide from "./pages/content/articles/cli-cloud-async.mjs";
import { MAINTAINED_LANGS, pagePath } from "./pages/shared.mjs";

const repo = "relayium/relayium";
const base = `https://github.com/${repo}/releases`;
const site = "https://relayium.com/";
const assets = ["checksums.txt", "checksums.txt.sig", ...["darwin", "linux", "windows"].flatMap(os =>
  ["amd64", "arm64"].map(arch => `relayium_${os}_${arch}.${os === "windows" ? "zip" : "tar.gz"}`))];
const local = path => readFileSync(`public/${path}`, "utf8");

class CheckError extends Error {}

function requireMatch(ok, label) {
  if (!ok) throw new CheckError(label);
}

// The feature milestone stays fixed when newer CLI versions ship. Only the
// "published CLI" references and newest release row track the moving tag.
function checkCopy(path, body, tag) {
  if (path.endsWith("releases/index.html")) {
    const tags = [...body.matchAll(/href="https:\/\/github\.com\/relayium\/relayium\/releases\/tag\/(v[\d.]+)"/g)];
    requireMatch(tags[0]?.[1] === tag && tags.length === RELEASES.length &&
      tags.every((m, i) => m[1] === RELEASES[i].version), "missing or stale release history");
    return;
  }
  if (path === "install.sh") {
    requireMatch(body.includes('REPO="relayium/relayium"') &&
      body.includes('BASE_URL="${RELAYIUM_BASE_URL:-https://github.com/${REPO}/releases/latest/download}"') &&
      body.includes('asset="relayium_${os}_${arch}.tar.gz"'), "unexpected installer source");
    return;
  }
  const facts = ["CLI v0.29.1", "relayium up ./report.pdf", "--burn", "--max-downloads 1", "--json",
    "expiresAt", "burnAfterRead", "maxDownloads", "null"];
  if (path === "llms.txt") {
    const versions = [...body.matchAll(/published CLI(?:'s)?(?: \(([^)]*)\))?/g)];
    requireMatch(versions.length && versions.every(m => m[1] === tag), "stale published CLI label");
    facts.push("repeat downloads for 24 hours", "verification download uses the only download");
  } else {
    facts.push("--ttl 1d", ...(path.startsWith("zh/")
      ? ["24 小时有效期，期间可重复下载", "回下载校验", "null 表示未知"]
      : ["24 hours of repeat downloads", "verification download", "If the limit is null, it is unknown"]));
  }
  for (const fact of facts) requireMatch(body.includes(fact), `missing guidance for ${fact}`);
}

function readPaths() {
  return ["install.sh", "llms.txt", ...MAINTAINED_LANGS.flatMap(lang =>
    [pagePath("releases", lang), pagePath(guide.slug, lang)])];
}

export function checkLocal(tag, read = local) {
  requireMatch(tag === RELEASES[0].version, `release history begins at ${RELEASES[0].version}`);
  for (const path of readPaths()) {
    try { checkCopy(path, read(path), tag); }
    catch (err) { throw new Error(`${path} — ${err.message}`); }
  }
  const pages = buildAllPages();
  for (const {path, html} of pages) requireMatch(read(path) === html, `stale generated page ${path}`);
  requireMatch(read("sitemap.xml") === buildSiteSitemap(), "stale sitemap.xml");
  return pages.length;
}

// Never include response text, a fetch exception or a temporary signed CDN
// URL in an error. Only fixed endpoints and validated asset names are used.
async function request(get, url, method = "GET") {
  const options = {method, redirect: "manual", signal: AbortSignal.timeout(15000)};
  try {
    return await get(url, options);
  } catch (err) {
    // Only a dropped probe without an HTTP response. Never retry a failed
    // status, validation, or TLS check. The same signal bounds both attempts.
    if (method !== "HEAD" || err?.cause?.code !== "UND_ERR_SOCKET" || options.signal.aborted) throw err;
    console.warn("The HEAD connection closed during the download check. Retrying once within the original timeout.");
    return get(url, options);
  }
}

async function text(get, url) {
  const r = await request(get, url);
  requireMatch(r.status === 200, `HTTP ${r.status}`);
  const chunks = [];
  let size = 0;
  for await (const chunk of r.body) {
    size += chunk.byteLength;
    requireMatch(size <= 2 * 1024 * 1024, "response too large");
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString("utf8");
}

export async function checkAssets(tag, get = fetch) {
  const latest = JSON.parse(await text(get, `https://api.github.com/repos/${repo}/releases/latest`));
  requireMatch(latest.tag_name === tag && latest.draft === false && latest.prerelease === false &&
    latest.html_url === `${base}/tag/${tag}`, "public stable release mismatch");
  for (const name of assets) {
    const url = `${base}/download/${tag}/${name}`;
    const matches = latest.assets.filter(asset => asset.name === name);
    requireMatch(matches.length === 1 && matches[0].browser_download_url === url &&
      matches[0].state === "uploaded" && Number.isSafeInteger(matches[0].size) && matches[0].size > 0, `missing or invalid asset ${name}`);
  }
  await Promise.all(assets.map(async name => {
    const url = `${base}/download/${tag}/${name}`;
    const alias = await request(get, `${base}/latest/download/${name}`, "HEAD");
    requireMatch(alias.status === 302 && alias.headers.get("location") === url, `installer points elsewhere for ${name}`);
    const target = await request(get, url, "HEAD");
    const cdn = new URL(target.headers.get("location") ?? "", site);
    requireMatch(target.status === 302 && cdn.origin === "https://release-assets.githubusercontent.com" &&
      !cdn.username && !cdn.password, `unexpected asset host for ${name}`);
    const file = await request(get, cdn, "HEAD");
    const size = latest.assets.find(asset => asset.name === name).size;
    requireMatch(file.status === 200 && Number(file.headers.get("content-length")) === size,
      `download unavailable or size mismatch for ${name}`);
  }));
  return assets.length;
}

export async function checkSite(tag, get = fetch) {
  const paths = readPaths();
  const results = await Promise.allSettled(paths.map(async path => {
    const url = site + path.replace(/index\.html$/, "");
    const body = await text(get, url);
    checkCopy(path, body, tag);
    if (path === "install.sh" || path === "llms.txt") requireMatch(body === local(path), "public file differs");
  }));
  const failed = results.flatMap((r, i) => {
    if (r.status === "fulfilled") return [];
    const reason = r.reason instanceof CheckError ? r.reason.message : "request failed";
    return [`${paths[i]} (${reason})`];
  });
  requireMatch(!failed.length, failed.join(", "));
  return paths.length;
}

async function main([tag, mode = "--local", ...extra]) {
  if (!/^v\d+\.\d+\.\d+$/.test(tag) || !["--local", "--assets", "--live"].includes(mode) || extra.length) {
    console.error("Usage: npm run check:cli-release -- vX.Y.Z [--local|--assets|--live]");
    process.exitCode = 2;
    return;
  }
  const checks = [["local pages", checkLocal]];
  if (mode !== "--local") checks.push(["public downloads", checkAssets]);
  if (mode === "--live") checks.push(["live site", checkSite]);
  for (const [label, check] of checks) {
    try { console.log(`OK ${tag} ${label} (${await check(tag)})`); }
    catch (e) {
      // Network exceptions can contain URLs. Only print our bounded diagnostics.
      const detail = e instanceof CheckError || check === checkLocal ? e.message : "could not verify response";
      console.error(`FAIL ${tag} ${label} — ${detail}`);
      process.exitCode = 1;
    }
  }
}

// Node resolves a symlink in import.meta.url but can keep it in argv[1].
if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))) {
  await main(process.argv.slice(2));
}
