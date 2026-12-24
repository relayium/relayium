// web/scripts/pages/apps-generated-twin.test.mjs — /apps is two artifacts, and
// they have to say the same thing.
//
// The SPA (src/lib/AppsPage.svelte, from the i18n tables) is what a person with
// JavaScript sees. The prose in content/apps.mjs is what a crawler, an answer
// engine, a link unfurler and a JS-less reader see — at the same URL. They
// drifted before: /device-inbox kept badging macOS "In testing" for three
// published releases because the page had two answers to "is the Mac app out",
// and only one of them was maintained. This file is the pair of eyes on that.
//
// The banned-claim list is IMPORTED from the SPA-side test rather than restated
// here, because two copies of a rule is the same defect one level up.
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { afterAll, beforeAll, describe, it, expect } from "vitest";
import apps from "./content/apps.mjs";
import { MAINTAINED_LANGS, FROZEN_LANGS } from "./shared.mjs";
import en from "../../src/lib/i18n/en.ts";
import zh from "../../src/lib/i18n/zh.ts";
import { FORBIDDEN_APP_CLAIMS, violatesClaim } from "../../src/lib/apps-claim-rules.ts";
import { generateWithAndroidManifest, WEB_ROOT } from "./android-manifest-fixture.mjs";

const APP = { en, zh };

/** Every string in a value, so a claim is caught wherever it was moved to. */
function strings(v, out = []) {
  if (typeof v === "string") out.push(v);
  else if (Array.isArray(v)) v.forEach((x) => strings(x, out));
  else if (v && typeof v === "object") Object.values(v).forEach((x) => strings(x, out));
  return out;
}

describe("public iOS availability across the repository and web guides", () => {
  it.each(["../README.md", "../apps/README.md", "../docs/README.md",
    "../docs/device-inbox-guide.md", "../docs/device-inbox-guide.zh-CN.md", "public/llms.txt"])(
    "%s links to the public iPhone and iPad listing", async (file) => {
      const text = await readFile(resolve(WEB_ROOT, file), "utf8");
      expect(text).toContain("https://apps.apple.com/app/id6801142976");
      expect(text).toMatch(/iPhone.{0,15}iPad/);
      expect(text).not.toMatch(/no public (?:Relayium )?iOS app|iOS development is paused|optional native apps are the macOS one|暂无公开客户端/i);
    });

  it.each(["howto-android-to-iphone", "howto-pc-to-phone-wirelessly"])(
    "%s distinguishes the browser from the App Store receiver in both languages", async (article) => {
      const text = await readFile(resolve(WEB_ROOT, "scripts/pages/content/articles", article + ".mjs"), "utf8");
      for (const lang of MAINTAINED_LANGS) {
        const copy = text.split("const " + lang + " = {")[1].split("const ")[0];
        expect(copy).toContain("App Store");
        expect(copy).toContain(lang === "en" ? "Device Inbox" : "设备收件箱");
      }
    });
});

describe("the generated /apps prose obeys the same claim rules as the SPA", () => {
  it.each(MAINTAINED_LANGS)("%s says none of the forbidden things", (lang) => {
    // Walked as VALUES, not as source text: apps.mjs's own comments name the
    // banned words in order to explain why they are banned, so a source-text
    // scan trips on its own documentation. (It did, on the first run.)
    const copy = strings(apps.langs[lang]);
    expect(copy.length, `${lang} has no copy to check`).toBeGreaterThan(15);
    for (const rule of FORBIDDEN_APP_CLAIMS) {
      expect(copy.find((s) => violatesClaim(s, rule)), `${lang}: ${rule.why}`).toBeUndefined();
    }
  });

  it("leaves the archived /apps pages their published copy", () => {
    // The seven are archived, not rewritten. They keep the release-status facts
    // macos-release-surface.test.mjs enforces (signed/notarized when there is a
    // download, "not publicly available yet" when there is not) and they do NOT
    // get the maintained platform copy — the only thing added to them is the
    // archived-translation notice the template renders.
    //
    for (const lang of FROZEN_LANGS) {
      const doc = apps.langs[lang];
      expect(doc, `${lang} lost its archived /apps page`).toBeTruthy();
      expect(doc.how.steps.length, `${lang} was given the maintained platform bullets`).toBe(4);
      expect(doc.compare.items.length, `${lang} was given the maintained comparison`).toBe(2);
    }
  });
});

describe("the maintained twin carries the same product facts as the SPA", () => {
  it("names both Apple mobile platforms, the actual minimum and the store on both surfaces", () => {
    for (const lang of MAINTAINED_LANGS) {
      const cards = APP[lang].appsPage.cards;
      expect(cards.android).toBeTruthy();
      expect(cards.windows).toBeTruthy();
      expect(cards.ios.cta).toContain("App Store");
      for (const doc of [apps.langs[lang], cards.ios]) {
        const copy = strings(doc).join("\n");
        for (const fact of ["iPhone", "iPad", "iOS 16", "iPadOS 16", "App Store"]) expect(copy).toContain(fact);
        expect(copy).not.toMatch(/no public iPhone|暂无公开客户端|iOS development is paused/i);
      }
    }
  });

  it("still answers the reader on those platforms, rather than going silent", () => {
    // Deleting three cards must not delete the answer they carried. The OS
    // names stay — what changes is that they point at the browser and the CLI,
    // which is what actually serves those readers today.
    const facts = {
      // Android left this sentence when it gained a card of its own; it must
      // not be listed among the platforms with no app.
      en: [/iPhone, iPad, Windows and Linux/, /command line/i, /nothing to install/i],
      zh: [/iPhone、iPad、Windows 与 Linux/, /命令行/, /无需安装/],
    };
    for (const lang of MAINTAINED_LANGS) {
      const prose = strings(apps.langs[lang]).join("\n");
      const spa = strings(APP[lang].appsPage).join("\n");
      for (const re of facts[lang]) {
        expect(prose, `${lang} static /apps drops ${re}`).toMatch(re);
        expect(spa, `${lang} SPA /apps drops ${re}`).toMatch(re);
      }
    }
  });

  it("names the Mac App Store on both surfaces", () => {
    // The listing is public (web/mac-app-store-release.json) and the page was
    // forbidden from saying so until 2026-08-28. Required positively, because
    // simply lifting the ban leaves a page that is just as silent and passes.
    for (const lang of MAINTAINED_LANGS) {
      expect(strings(apps.langs[lang]).join("\n"), `${lang} static /apps hides the App Store channel`)
        .toMatch(/Mac App Store/);
      expect(strings(APP[lang].appsPage).join("\n"), `${lang} SPA /apps hides the App Store channel`)
        .toMatch(/Mac App Store/);
    }
  });

  it("carries the Web-versus-native section on both surfaces, with the same heading", () => {
    for (const lang of MAINTAINED_LANGS) {
      expect(apps.langs[lang].compare.heading, `${lang} static heading`)
        .toBe(APP[lang].appsPage.chooser.heading);
      // Three blocks on the static side (web, macOS, everywhere else) against
      // the SPA's two columns plus its footnote — same three facts, laid out
      // for two different media.
      expect(apps.langs[lang].compare.items.length, `${lang} static comparison`).toBe(3);
    }
  });

  it("makes the same five macOS claims in the prose that the SPA makes in the cards", () => {
    const CLAIMS = {
      en: [/menu bar/i, /Share menu/i, /Open With/i, /opens in the app/i, /Device Inbox/i],
      zh: [/菜单栏/, /分享」菜单/, /打开方式/, /直接在应用里打开/, /设备收件箱/],
    };
    for (const lang of MAINTAINED_LANGS) {
      const prose = strings(apps.langs[lang].compare).join("\n");
      const spa = strings(APP[lang].appsPage.chooser).join("\n");
      for (const re of CLAIMS[lang]) {
        expect(prose, `${lang} static comparison drops ${re}`).toMatch(re);
        expect(spa, `${lang} SPA comparison drops ${re}`).toMatch(re);
      }
    }
  });
});

// ── the Android download, on BOTH renderers ─────────────────────────────────
//
// /apps has two renderers with two different code paths: the eight localized
// twins come from `mode-template.mjs`, and the ENGLISH route has no twin at all
// — its crawler shell is built by `shells.mjs`'s proseBody. An anchor added to
// one reaches half the readers, and the half it misses is the larger one.
//
// The generic "Relayium publishes no app for those platforms" denial and an
// Android card cannot coexist: one of them is wrong whichever way round it is.
describe("the Android APK is reachable from the generated pages, not just described", () => {

  // ── the canonical manifest must be byte-identical afterwards ──────────────
  //
  // Not a formality. The first version of the fixture helper WROTE this file
  // and restored it, and under concurrent Vitest the restore lost: the
  // checked-in manifest was left holding a different value than it started
  // with. A generator fixture that can change the thing it is measuring is a
  // producer defect, not a flaky assertion, so the property is asserted
  // directly and it holds whatever state the checkout starts in.
  let canonicalBefore;
  beforeAll(async () => {
    canonicalBefore = await readFile(resolve(WEB_ROOT, "android-release.json"));
  });
  afterAll(async () => {
    const after = await readFile(resolve(WEB_ROOT, "android-release.json"));
    expect(
      after.equals(canonicalBefore),
      "web/android-release.json was modified by a test fixture",
    ).toBe(true);
  });
  const PUBLISHED = {
    schema: 1,
    android: {
      available: true,
      applicationId: "com.relayium.android",
      versionCode: 2,
      versionName: "0.1.1",
      downloadUrl:
        "https://github.com/relayium/relayium/releases/download/android-v0.1.1/Relayium-0.1.1-2.apk",
      sha256: "a".repeat(64),
      size: 41184124,
      notes: { en: "Preview.", zh: "预览版。" },
    },
  };

  /**
   * Isolated, never against the checkout.
   *
   * The first version wrote the real `web/android-release.json` and restored
   * it. Vitest runs test FILES concurrently, so another file could observe the
   * fixture — and the restore could lose, leaving the canonical manifest
   * actually changed. See `android-manifest-fixture.mjs`.
   */
  const generateWith = (doc) =>
    generateWithAndroidManifest(doc, `
      const apps = (await import(IMPORTS.apps)).default;
      const { renderModePage } = await import(IMPORTS.modeTemplate);
      const { proseBody } = await import(IMPORTS.shells);
      const langs = {};
      for (const lang of ["en", "zh"]) {
        langs[lang] = {
          androidDownload: apps.langs[lang].androidDownload ?? null,
          prose: JSON.stringify(apps.langs[lang]),
          twin: renderModePage({ slug: "apps", lang, doc: apps.langs[lang], updated: apps.updated }),
        };
      }
      langs.en.shell = proseBody(apps.langs.en);
      process.stdout.write(JSON.stringify(langs));
    `);

  it("keeps the App Store link in both generated pages independently of the APK", () => {
    const out = generateWith({ schema: 1, android: { available: false } });
    for (const page of [out.en.shell, out.zh.twin]) {
      expect(page).toContain('href="https://apps.apple.com/app/id6801142976"');
    }
  });

  it("renders a real APK anchor on the localized twin and the English shell", () => {
    const out = generateWith(PUBLISHED);
    for (const lang of MAINTAINED_LANGS) {
      expect(out[lang].androidDownload, `${lang} has no Android pointer`).toBeTruthy();
      expect(out[lang].androidDownload.href).toBe(PUBLISHED.android.downloadUrl);
      // The label names the exact build, from the manifest.
      expect(out[lang].androidDownload.label).toContain("0.1.1");
      // The localized twin renders it as a real anchor.
      expect(out[lang].twin, `${lang} twin has no APK anchor`).toContain(
        PUBLISHED.android.downloadUrl,
      );
    }
    // …and so does the English crawler shell, which is a DIFFERENT function
    // (`shells.mjs` proseBody) reading the same field. Asserting both is the
    // point: an anchor added to one renderer silently misses the other, and
    // English is the route with no localized twin to fall back on.
    expect(out.en.shell, "the English shell has no APK anchor").toContain(
      PUBLISHED.android.downloadUrl,
    );
  });

  it("never pairs an Android card with a blanket no-app denial", () => {
    const out = generateWith(PUBLISHED);
    for (const lang of MAINTAINED_LANGS) {
      expect(out[lang].prose, `${lang} names Android`).toMatch(/Android/);
      // The denial sentence must have stopped covering Android: an Android card
      // and "Relayium publishes no app for those platforms" cannot both be
      // right, whichever way round they are.
      const denial = lang === "en"
        ? /iPhone, iPad, Android, Windows and Linux/
        : /iPhone、iPad、Android、Windows 与 Linux/;
      expect(out[lang].prose, `${lang} still groups Android with the no-app platforms`)
        .not.toMatch(denial);
      expect(out[lang].twin, `${lang} twin still carries the old denial`).not.toMatch(denial);
    }
  });

  it("offers no anchor at all while the manifest advertises nothing", () => {
    const out = generateWith({ schema: 1, android: { available: false } });
    for (const lang of MAINTAINED_LANGS) {
      expect(out[lang].androidDownload, `${lang} offered an APK it has none of`).toBeNull();
      expect(out[lang].twin).not.toMatch(/releases\/download\/android-v/);
    }
    expect(out.en.shell).not.toMatch(/releases\/download\/android-v/);
  });
});
