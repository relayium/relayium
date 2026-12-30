// Run each browser scenario against a fresh loopback database and blob directory.
// The fixture has its own verified synthetic account. Never consume an external login.
import { DatabaseSync } from "node:sqlite";
import { join } from "node:path";
import { randomBytes, randomUUID } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";
import { startGoServer } from "./go-server.mjs";

const scenarios = ["collection", "collection-delivery", "collection-forms", "collection-continuity", "collection-account"];
const selected = process.argv.slice(2);
for (const name of selected.length ? selected : scenarios) {
  if (!scenarios.includes(name)) throw new Error("Unknown collection scenario");
  const root = name === "collection-account" ? await mkdtemp(join(tmpdir(), "collection-account-")) : undefined;
  let server;
  try {
    const start = (key = "") => startGoServer({
      port: 19193, root,
      env: { RELAYIUM_MAIL_TRANSPORT: "dev-log-links", RELAYIUM_COLLECTION_KEY_FILE: key },
    });
    server = await start();
    const post = async (path, body) => {
      const response = await fetch(server.base + "/api/auth/" + path, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body), redirect: "error",
      });
      await response.body?.cancel();
      if (!response.ok) throw new Error(path + " failed (" + response.status + ")");
      return response.headers;
    };
    function localSession(headers) {
      const cookie = headers.getSetCookie().find(value => value.startsWith("relayium_session="));
      if (!cookie) throw new Error("No local session");
      return cookie.split(";")[0].slice("relayium_session=".length);
    }
    async function registerFixture() {
      const email = "collect-" + randomUUID().slice(0, 8) + "@example.invalid";
      const password = randomUUID();
      await post("register", { email, password });
      let token;
      for (let attempt = 0; attempt < 120 && !token; attempt++) {
        const line = server.log().split("\n").find(row => row.includes("verify email for " + email + ":"));
        token = line?.match(/[?#&]token=([A-Za-z0-9_%-]+)/)?.[1];
        if (!token) await delay(250);
      }
      if (!token) throw new Error("Missing local verification message");
      const verified = await post("email/verify", { token: decodeURIComponent(token), password });
      const session = localSession(verified);
      if (!root) {
        // These four local-key compatibility cases start with an enrolled account.
        const headers = { "Content-Type": "application/json", Cookie: "relayium_session=" + session };
        const { owner, collectionAgreement } = await (await fetch(server.base + "/api/collections", { headers })).json();
        if (!owner || collectionAgreement !== "collection-local-v1") throw new Error("Expected local mode");
        const activation = await fetch(server.base + "/api/collections/agreement", {
          method: "PUT", headers, body: JSON.stringify({owner, notice: collectionAgreement, accepted: true}),
        });
        if (activation.status !== 204) throw new Error("Local collection activation failed");
      }
      return { email, password, session };
    }
    const { email, password, session } = await registerFixture();
    // The pagination / resume fixtures require a Plus-sized collection.
    // startGoServer owns this new temp directory, never a caller-provided DB.
    if (name !== "collection") {
      const db = new DatabaseSync(join(server.root, "relayium.db"));
      try {
        db.exec("PRAGMA busy_timeout=5000");
        const setup = db.prepare("UPDATE users SET plan_id = 'plus' WHERE email = ?");
        if (setup.run(email).changes !== 1) throw new Error("Expected one isolated fixture account");
      } finally {
        db.close();
      }
    }
    if (root) {
      const { checkLogin } = await import("./collection-account.mjs");
      await checkLogin(server.base, email, password, async () => {
        await server.stop();
        const file = join(root, "fixture.key");
        await writeFile(file, randomBytes(32), {mode: 0o600, flag: "wx"});
        server = await start(file);
      });
      continue;
    }
    delete process.env.COLLECTION_TEST_OTHER_SESSION;
    delete process.env.COLLECTION_TEST_NEW_SESSION;
    if (name === "collection" || name === "collection-continuity") {
      // A new browser must sign in independently of the originating browser.
      const fresh = localSession(await post("password/login", { email, password }));
      if (fresh === session) throw new Error("Expected distinct local logins");
      process.env.COLLECTION_TEST_NEW_SESSION = fresh;
    }
    if (name === "collection") {
      const other = await registerFixture();
      process.env.COLLECTION_TEST_OTHER_SESSION = other.session;
    }
    delete process.env.COLLECTION_SCREENSHOTS;
    process.env.COLLECTION_TEST_URL = server.base;
    process.env.COLLECTION_TEST_SESSION = session;
    console.log("Running " + name);
    await import("./" + name + ".mjs");
  } finally {
    delete process.env.COLLECTION_TEST_OTHER_SESSION;
    delete process.env.COLLECTION_TEST_NEW_SESSION;
    delete process.env.COLLECTION_TEST_SESSION;
    delete process.env.COLLECTION_TEST_URL;
    try { await server?.stop(); }
    finally { if (root) await rm(root, { recursive: true, force: true }); }
  }
}
