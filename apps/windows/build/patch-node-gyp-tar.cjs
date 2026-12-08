// Backport the download change in nodejs/node-gyp#3396 to the pinned 12.4.0
// installer until @electron/rebuild uses a release with tar 8 support.
const { createHash } = require("node:crypto");
const { existsSync, readFileSync, writeFileSync } = require("node:fs");
const { createRequire } = require("node:module");
const path = require("node:path");

function patchHeaderInstaller() {
  const builderManifest = path.resolve(__dirname, "../node_modules/electron-builder/package.json");
  if (!existsSync(builderManifest)) return; // Production-only dependency install.
  const builder = createRequire(builderManifest);
  const lib = createRequire(builder.resolve("app-builder-lib/package.json"));
  const rebuild = createRequire(lib.resolve("@electron/rebuild"));
  const gyp = createRequire(rebuild.resolve("node-gyp/package.json"));
  const file = gyp.resolve("./lib/install.js");
  const source = readFileSync(file, "utf8");
  const originalHash = "f0a0017fec48692a8eb8922b6eaff8d12f4a4eb1af4e42f23efa3e8797dff2c3";
  const digest = (text) => createHash("sha256").update(text).digest("hex");
  const before = `              tar.extract({
                strip: 1,
                cwd: tarExtractDir,
                filter: isValid,
                onwarn
              })`;
  const after = `              async (source) => {
                await tar.extract({
                  input: source.iterator({ destroyOnReturn: false }),
                  strip: 1,
                  cwd: tarExtractDir,
                  filter: isValid,
                  onwarn
                })
                // The checksum covers the entire response, including trailing padding.
                await require('node:stream/promises').finished(source.resume())
              }`;
  if (source.includes(after) && digest(source.replace(after, before)) === originalHash) return;
  if (digest(source) !== originalHash || !source.includes(before)) {
    throw new Error("Review the node-gyp tar compatibility patch for the installed version");
  }
  writeFileSync(file, source.replace(before, after));
}

patchHeaderInstaller();
