import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import path from "node:path";
import { expect, it } from "vitest";

const require = createRequire(import.meta.url);
const builder = createRequire(require.resolve("app-builder-lib/package.json"));
const squirrel = createRequire(builder.resolve("electron-builder-squirrel-windows/package.json"));
const winstaller = createRequire(squirrel.resolve("electron-winstaller"));

it("packs selected files into an ASAR readable by the installer", async () => {
  const root = await mkdtemp(path.join(tmpdir(), "relayium-asar-"));
  try {
    const src = path.join(root, "src");
    await mkdir(src);
    await writeFile(path.join(src, "included.txt"), "included");
    await writeFile(path.join(src, "excluded.log"), "excluded");
    const archive = path.join(root, "app.asar");
    await builder("@electron/asar").createPackageWithOptions(src, archive, {
      globOptions: { ignore: "**/*.log" },
    });
    const reader = winstaller("@electron/asar");
    expect(reader.extractFile(archive, "included.txt").toString()).toBe("included");
    expect(reader.listPackage(archive).map((p: string) => path.basename(p))).toEqual(["included.txt"]);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

it("removes only tracked installer directories with both temp cleanup APIs", async () => {
  const root = await mkdtemp(path.join(tmpdir(), "relayium-installer-"));
  const temp = winstaller("temp").track();
  try {
    const retained = path.join(root, "retained");
    await writeFile(retained, "keep");
    for (const sync of [false, true]) {
      const directory = temp.mkdirSync({ dir: root, prefix: "installer-" });
      await writeFile(path.join(directory, "payload"), "remove");
      const result = sync ? temp.cleanupSync() : await temp.cleanup();
      expect(result.dirs).toBe(1);
      expect(existsSync(directory)).toBe(false);
      expect(existsSync(retained)).toBe(true);
    }
  } finally {
    temp.track(false);
    await rm(root, { recursive: true, force: true });
  }
});
