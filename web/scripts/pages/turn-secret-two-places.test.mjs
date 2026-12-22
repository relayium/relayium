// Keep the server and the relay configuration separate. Never interpolate credentials in argv.
import { describe, it, expect } from "vitest";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const repo = (p) => readFileSync(resolve(process.cwd(), "..", p), "utf8");

const compose = repo("docker-compose.yml");
const doc = repo("docs/self-hosting.md");
const mainGo = repo("server/main.go");

/** The body of one top-level service in docker-compose.yml, by name. */
function service(name) {
  const lines = compose.split("\n");
  const start = lines.findIndex((l) => l === `  ${name}:`);
  expect(start, `docker-compose.yml has no \`${name}:\` service`).toBeGreaterThan(-1);
  const rest = lines.slice(start + 1);
  // A service ends at the next line indented exactly two spaces — INCLUDING a
  // comment, because the block comment introducing `coturn:` sits at that indent
  // and belongs to coturn. (Comments written inside a service body are indented
  // deeper, with the key they annotate.) Reading it as part of `server:` is not
  // hypothetical: that comment quotes the very passthrough this test forbids, so
  // a laxer boundary makes assertion 1 fail on the text that explains it.
  const end = rest.findIndex((l) => /^ {2}\S/.test(l));
  return (end === -1 ? rest : rest.slice(0, end)).join("\n");
}

describe("the relay profile's TURN secret must be set in two places", () => {
  it("does not inject RELAYIUM_TURN_SECRET into the server service", () => {
    // Adding it here looks like the obvious fix and is a regression: see the
    // header. If this ever fails, the fix is NOT to delete the assertion — it is
    // to check whether `environment:` still outranks `env_file:`, and to rewrite
    // docs/self-hosting.md's two-place instruction before relaxing anything.
    expect(service("server")).not.toMatch(/RELAYIUM_TURN_(SECRET|URLS)\s*:/);
  });

  it("requires a validated, file-mounted secret and keeps its value out of process arguments", () => {
    const coturn = service("coturn");
    expect(coturn).not.toMatch(/--static-auth-secret|RELAYIUM_TURN_SECRET|server\/\.env/);
    expect(coturn).toContain("/run/secrets/turn_config");
    expect(coturn).toContain('exec turnserver -c "$$cfg"');
    expect(coturn).toContain("exit 1");
    expect(compose).toContain("file: ./.relayium-secrets/turnserver.conf");
    expect(repo(".gitignore")).toContain("/.relayium-secrets/");
    const ignored = repo(".dockerignore").split("\n");
    for (const pattern of ["**/.relayium-secrets", "**/*.db-*", "**/*.sqlite-*", "**/.env.*", "**/*.key"]) {
      expect(ignored).toContain(pattern);
    }
  });

  it("still disables TURN on an empty secret, which is what makes the failure silent", () => {
    // The load-bearing fact under both warnings. If the server ever starts
    // erroring on an empty secret instead of quietly disabling TURN, the
    // "silent" framing in the compose comment and the guide is wrong and both
    // should be rewritten — so this assertion exists to force that reread.
    expect(mainGo).toMatch(
      /flag\.String\(\s*"turn-secret",\s*envStr\("RELAYIUM_TURN_SECRET",\s*""\),\s*"[^"]*empty disables TURN/,
    );
  });

  it("documents both places and gives a check that catches the silent case", () => {
    expect(doc).toMatch(/two places/i);
    expect(doc).toContain("TURN configuration missing, invalid or inconsistent");
    expect(doc).toContain(".relayium-secrets/turnserver.conf");
    expect(doc).not.toContain("docker compose exec server env");
    expect(doc).not.toContain("RELAYIUM_TURN_SECRET=changeme");
  });

  it("keeps a project-root .env out of git, for existing hosts migrating from earlier versions", () => {
    // server/.gitignore has always covered server/.env. The root one is the file
    // Compose interpolates from, and it was not ignored.
    expect(repo(".gitignore")).toMatch(/^\/\.env$/m);
  });
});
