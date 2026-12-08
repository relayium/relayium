const { createHash } = require("node:crypto");
const { existsSync, readFileSync, writeFileSync } = require("node:fs");
const { createRequire } = require("node:module");
const path = require("node:path");

// Backport the download change in nodejs/node-gyp#3396 to the pinned 12.4.0
// installer until @electron/rebuild uses a release with tar 8 support.
function patchHeaderInstaller(lib) {
  const rebuild = createRequire(lib.resolve("@electron/rebuild"));
  const gyp = createRequire(rebuild.resolve("node-gyp/package.json"));
  const file = gyp.resolve("./lib/install.js");
  const originalHash = "f0a0017fec48692a8eb8922b6eaff8d12f4a4eb1af4e42f23efa3e8797dff2c3";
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
  patchSource(file, originalHash, before, after);
}

function patchSource(file, originalHash, before, after) {
  const source = readFileSync(file, "utf8");
  const digest = (text) => createHash("sha256").update(text).digest("hex");
  if (source.includes(after) && digest(source.replace(after, before)) === originalHash) return;
  if (digest(source) !== originalHash || !source.includes(before)) {
    throw new Error(`Review the packaging compatibility patch for ${file}`);
  }
  writeFileSync(file, source.replace(before, after));
}

// temp 0.9.4 tracks literal paths. Bridge its callback and sync cleanup calls
// to rimraf 6, which accepts promises and names its retry limit maxRetries.
function patchTempCleanup(lib) {
  let squirrelManifest;
  try {
    squirrelManifest = lib.resolve("electron-builder-squirrel-windows/package.json");
  } catch (error) {
    if (error.code === "MODULE_NOT_FOUND") return; // npm ci --omit=peer
    throw error;
  }
  const squirrel = createRequire(squirrelManifest);
  const winstaller = createRequire(squirrel.resolve("electron-winstaller"));
  const file = winstaller.resolve("temp");
  const before = `let rimraf     = require('rimraf');
let mkdirp     = require('mkdirp');
let osTmpdir   = require('os').tmpdir();

const rimrafSync = rimraf.sync;`;
  const after = `const { rimraf: remove, rimrafSync: removeSync } = require('rimraf');
let mkdirp     = require('mkdirp');
let osTmpdir   = require('os').tmpdir();

const rimraf = require('node:util').callbackify((file, opts) =>
  remove(file, { maxRetries: opts.maxBusyTries }));
const rimrafSync = (file, opts) => removeSync(file, { maxRetries: opts.maxBusyTries });`;
  patchSource(file, "ab00e9972ccbd639a4558519f40ad6839cb2c616b3da6cb9c12dea2828c6c9c9", before, after);
}

function patchPackager() {
  const builderManifest = path.resolve(__dirname, "../node_modules/electron-builder/package.json");
  if (!existsSync(builderManifest)) return; // Production-only dependency install.
  const builder = createRequire(builderManifest);
  const lib = createRequire(builder.resolve("app-builder-lib/package.json"));
  patchHeaderInstaller(lib);
  patchTempCleanup(lib);
}

patchPackager();
