import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { expect, it } from "vitest";

const require = createRequire(import.meta.url);
const builder = createRequire(require.resolve("app-builder-lib/package.json"));
const gyp = require.resolve("node-gyp/bin/node-gyp.js");
const run = promisify(execFile);
const digest = (data: Buffer) => createHash("sha256").update(data).digest("hex");

it("installs node-gyp headers through the packager tree and checks the whole download", async () => {
  const root = await mkdtemp(path.join(tmpdir(), "relayium-headers-"));
  const server = createServer();
  try {
    const fixture = "fixture header\n";
    await writeFile(path.join(root, "node.h"), fixture);
    const file = path.join(root, "headers.tar");
    const tar = builder("tar");
    await tar.create({ file, cwd: root, prefix: "headers", portable: true }, ["node.h"]);
    const unpacked = path.join(root, "unpacked");
    await mkdir(unpacked);
    await tar.extract({ file, cwd: unpacked, strip: 1 });
    expect(await readFile(path.join(unpacked, "node.h"), "utf8")).toBe(fixture);

    // Send ordinary tar padding after the end marker in a separate chunk.
    const archive = await readFile(file);
    const padding = Buffer.alloc(128 * 1024);
    const library = Buffer.from("fixture import library");
    const version = "24.15.0";
    const filename = `node-v${version}-headers.tar.gz`;
    let expected = digest(Buffer.concat([archive, padding]));
    server.on("request", (req, res) => {
      if (req.url?.endsWith("/" + filename)) {
        res.write(archive);
        setImmediate(() => res.end(padding));
      } else if (req.url?.endsWith("/SHASUMS256.txt")) {
        res.end(`${expected}  ${filename}\n${digest(library)}  win-x64/node.lib\n`);
      } else if (req.url?.endsWith("/win-x64/node.lib")) {
        res.end(library);
      } else {
        res.writeHead(404).end();
      }
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const address = server.address();
    if (!address || typeof address === "string") throw new Error("missing loopback port");
    const install = (cache: string) => run(process.execPath, [
      gyp, "install", version, "--target_arch=x64", "--devdir=" + path.join(root, cache),
      "--dist-url=http://127.0.0.1:" + address.port,
    ], { env: { ...process.env, NO_PROXY: "127.0.0.1", no_proxy: "127.0.0.1" } });
    await install("good");
    expect(await readFile(path.join(root, "good", version, "node.h"), "utf8")).toBe(fixture);
    expected = digest(archive);
    await expect(install("bad")).rejects.toThrow(/local checksum .* not match remote/);
  } finally {
    server.closeAllConnections();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await rm(root, { recursive: true, force: true });
  }
}, 30_000);
