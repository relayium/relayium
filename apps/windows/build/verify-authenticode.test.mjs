import { test } from "node:test";
import assert from "node:assert/strict";
import { verifyInstaller } from "./verify-authenticode.mjs";

test("bind a valid timestamped signature to expected publisher and installer bytes", () => {
  const pin = "a".repeat(64);
  const hash = "b".repeat(64);
  const ok = { status: 0, stdout: pin.toUpperCase() + " " + hash + "\n" };
  const file = "setup ' $().exe";
  assert.equal(verifyInstaller(file, pin, (_, args, opts) => {
    assert.ok(!args.join(" ").includes(file));
    assert.ok(opts.env.RELAYIUM_VERIFY_PATH.endsWith(file));
    return ok;
  }), hash);
  for (const response of [{...ok, status: 1}, {...ok, status: null}, {status: 0, stdout: hash+" "+hash},
      {status: 0, stdout: ""}, {status: 0, stdout: ok.stdout+"tampered"}]) {
    assert.throws(() => verifyInstaller(file, pin, () => response));
  }
  assert.throws(() => verifyInstaller(file, "", () => ok));
});
