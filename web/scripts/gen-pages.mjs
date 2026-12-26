// web/scripts/gen-pages.mjs — writes all static pages (legal, landing, articles) + sitemap into public/.
// Run via `npm run gen:pages`; also runs automatically before dev/build.
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { CLIENT_POLICY_FILE } from "./stage-macos-release.mjs";
import { ANDROID_RELEASE_FILE, PUBLISHED_ANDROID_FEED_PATH } from "./stage-android-release.mjs";
import privacy from "./pages/content/legal/privacy.mjs";
import terms from "./pages/content/legal/terms.mjs";
import security from "./pages/content/legal/security.mjs";
import support from "./pages/content/legal/support.mjs";
import releases from "./pages/content/releases.mjs";
import landing from "./pages/content/landing.mjs";
import crossNetwork from "./pages/content/cross-network.mjs";
import offlineTransfer from "./pages/content/offline-transfer.mjs";
import apps from "./pages/content/apps.mjs";
import guidesIndex from "./pages/content/guides-index.mjs";
import { CATEGORY_HUBS } from "./pages/content/category-index.mjs";
import compareSnapdrop from "./pages/content/articles/compare-snapdrop.mjs";
import compareAirdrop from "./pages/content/articles/compare-airdrop.mjs";
import compareWetransfer from "./pages/content/articles/compare-wetransfer.mjs";
import howtoAndroidToIphone from "./pages/content/articles/howto-android-to-iphone.mjs";
import howtoPcToPhoneWirelessly from "./pages/content/articles/howto-pc-to-phone-wirelessly.mjs";
import howtoLargeFilesWithoutCloud from "./pages/content/articles/howto-large-files-without-cloud.mjs";
import cliGettingStarted from "./pages/content/articles/cli-getting-started.mjs";
import cliBackupSsh from "./pages/content/articles/cli-backup-server-ssh.mjs";
import cliSendToSomeone from "./pages/content/articles/cli-send-to-someone.mjs";
import cliServerToServer from "./pages/content/articles/cli-server-to-server.mjs";
import cliSyncLargeFolder from "./pages/content/articles/cli-sync-large-folder.mjs";
import cliCloudAsync from "./pages/content/articles/cli-cloud-async.mjs";
import howtoShareFileExpiringLink from "./pages/content/articles/howto-share-file-expiring-link.mjs";
import guidesSelfHost from "./pages/content/articles/guides-self-host.mjs";
import howtoSendFilesBetweenComputers from "./pages/content/articles/howto-send-files-between-computers.mjs";
import compareCroc from "./pages/content/articles/compare-croc.mjs";
import guidesHowEncryptionWorks from "./pages/content/articles/guides-how-encryption-works.mjs";
import compareGoogleDrive from "./pages/content/articles/compare-google-drive.mjs";
import compareRsync from "./pages/content/articles/compare-rsync.mjs";
import compareFirefoxSend from "./pages/content/articles/compare-firefox-send.mjs";
import howtoTransferByQrCode from "./pages/content/articles/howto-transfer-by-qr-code.mjs";
import guidesReceiveFromCli from "./pages/content/articles/guides-receive-from-cli.mjs";
import howtoSendAFolder from "./pages/content/articles/howto-send-a-folder.mjs";
import guidesAlwaysOnService from "./pages/content/articles/guides-always-on-service.mjs";
import howtoAutomateServerBackups from "./pages/content/articles/howto-automate-server-backups.mjs";
import compareLocalsend from "./pages/content/articles/compare-localsend.mjs";
import compareScp from "./pages/content/articles/compare-scp.mjs";
import compareMagicWormhole from "./pages/content/articles/compare-magic-wormhole.mjs";
import compareNextcloud from "./pages/content/articles/compare-nextcloud.mjs";
import compareDropbox from "./pages/content/articles/compare-dropbox.mjs";
import howtoAirdropForWindowsAndroid from "./pages/content/articles/howto-airdrop-for-windows-android.mjs";
import howtoMacToWindows from "./pages/content/articles/howto-mac-to-windows.mjs";
import howtoSameWifi from "./pages/content/articles/howto-same-wifi.mjs";
import guidesWhatIsP2pFileTransfer from "./pages/content/articles/guides-what-is-p2p-file-transfer.mjs";
import guidesIsItSafe from "./pages/content/articles/guides-is-it-safe.mjs";
import guidesOwnNode from "./pages/content/articles/guides-own-node.mjs";
import howtoSendTextBetweenDevices from "./pages/content/articles/howto-send-text-between-devices.mjs";
import guidesDeviceInboxServer from "./pages/content/articles/guides-device-inbox-server.mjs";
import {
  buildLegalPages,
  buildLandingPages,
  buildArticlePages,
  buildGuidesIndexPages,
  buildCategoryIndexPages,
  buildReleasesPages,
  buildModePages,
  buildSitemap,
  articleLinksByLang,
  articleGroupsByLang,
} from "./pages/build-pages.mjs";
import { renderNotFoundPage } from "./pages/notfound-template.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const publicDir = resolve(here, "..", "public");
const legalDocs = [privacy, terms, security, support];
/** Every article, in import order. Exported so related-map.test.mjs can check
 *  the curated map against the real list rather than a copy that would drift. */
export const articles = [
  compareSnapdrop,
  compareAirdrop,
  compareWetransfer,
  howtoAndroidToIphone,
  howtoPcToPhoneWirelessly,
  howtoLargeFilesWithoutCloud,
  cliGettingStarted,
  cliBackupSsh,
  cliSendToSomeone,
  cliServerToServer,
  cliSyncLargeFolder,
  cliCloudAsync,
  howtoShareFileExpiringLink,
  guidesSelfHost,
  howtoSendFilesBetweenComputers,
  compareCroc,
  guidesHowEncryptionWorks,
  compareGoogleDrive,
  compareRsync,
  compareFirefoxSend,
  howtoTransferByQrCode,
  guidesReceiveFromCli,
  howtoSendAFolder,
  guidesAlwaysOnService,
  howtoAutomateServerBackups,
  compareLocalsend,
  compareScp,
  compareMagicWormhole,
  compareNextcloud,
  compareDropbox,
  howtoAirdropForWindowsAndroid,
  howtoMacToWindows,
  howtoSameWifi,
  guidesWhatIsP2pFileTransfer,
  guidesIsItSafe,
  guidesOwnNode,
  howtoSendTextBetweenDevices,
  guidesDeviceInboxServer,
];

const MODES = [
  { def: crossNetwork, slug: "cross-network" },
  { def: offlineTransfer, slug: "offline-transfer" },
  { def: apps, slug: "apps" },
];
// English-only SPA routes: served by the per-route shells
// (vite-plugin-route-shells.ts), not by a generated directory — hence no
// trailing slash. Identified by slug, not by a literal path: buildSitemap
// resolves the URL through urlPath() and fails the build when a slug here is
// not registered in SPA_ONLY_EN_SLUGS.
import { discoveryPages, supplement } from "./pages/discovery.mjs";
import { checked } from "./pages/content/discovery.mjs";
const SPA_PAGES = ["pricing","cli","device-inbox"].map(slug=>({slug, updated: checked}));

/** Every generated page, as [{ path, html }]. Exported so the site-graph test
 *  can check the real output (duplicate titles, orphans, dead internal links)
 *  instead of a hand-maintained copy of this wiring that would drift. */

export function buildAllPages() {
  return [
    ...buildLegalPages(legalDocs),
    ...buildReleasesPages(releases),
    ...buildLandingPages(landing, articleLinksByLang(articles), guidesIndex),
    ...buildArticlePages(articles),
    ...buildGuidesIndexPages(guidesIndex, articleGroupsByLang(articles)),
    ...CATEGORY_HUBS.flatMap((hub) =>
      buildCategoryIndexPages(hub, guidesIndex, articleGroupsByLang(articles)),
    ),
    ...buildModePages(crossNetwork, { slug: "cross-network" }),
    ...buildModePages(offlineTransfer, {
      slug: "offline-transfer",
      learn: articleLinksByLang([cliCloudAsync]),
    }),
    ...buildModePages(apps, { slug: "apps" }),
    { path: "404.html", html: renderNotFoundPage() },
  ].map(supplement).concat(discoveryPages().map(({ url, html }) => ({ path: url.slice(1) + "index.html", html })));
}

/** The sitemap XML for the whole site. */
export function buildSiteSitemap() {
  return buildSitemap(legalDocs, {
    home: true,
    homeUpdated: checked,
    resources: discoveryPages().map(p => ({ url: p.url, updated: checked })),
    landing,
    articles,
    guidesIndex,
    categoryHubs: CATEGORY_HUBS,
    modes: MODES,
    spaPages: SPA_PAGES,
    releases,
  });
}

async function main() {
  const pages = buildAllPages();
  for (const page of pages) {
    const abs = join(publicDir, page.path);
    await mkdir(dirname(abs), { recursive: true });
    await writeFile(abs, page.html, "utf8");
  }
  await writeFile(join(publicDir, "sitemap.xml"), buildSiteSitemap(), "utf8");
  // The native client policy, published verbatim.
  //
  // `native-client-policy.json` is the canonical document — the one a person
  // edits to raise the minimum supported macOS version, and the one
  // `stage-macos-release.mjs` derives the Sparkle critical-update threshold
  // from. The copy under `public/` is what the macOS client actually fetches,
  // and it exists because nothing else in the build serves a JSON file from the
  // web root. Copied rather than re-serialized, so raising a requirement is one
  // edit in one file and the two cannot say different things.
  const policy = join(publicDir, "apps", "macos", "client-policy.json");
  await mkdir(dirname(policy), { recursive: true });
  await writeFile(policy, await readFile(resolve(here, "..", CLIENT_POLICY_FILE), "utf8"), "utf8");

  // The Android update feed, published verbatim from the same canonical
  // document the website itself imports.
  //
  // Copied rather than re-serialized, for exactly the reason the macOS client
  // policy above is: the manifest decides BOTH what /apps offers and what an
  // installed Android build is told when it checks for an update, and those two
  // must not be able to disagree. One file, one edit, two consumers.
  //
  // It is deliberately NOT part of `native-releases.json`. That document is
  // owned by the macOS release stager and is inside its declared artifact scope
  // (`macos-release-candidate.mjs`), so an Android edit there would land inside
  // a macOS release candidate and trip its scope check.
  const androidFeed = join(publicDir, ...PUBLISHED_ANDROID_FEED_PATH.split("/").slice(1));
  await mkdir(dirname(androidFeed), { recursive: true });
  await writeFile(androidFeed, await readFile(resolve(here, "..", ANDROID_RELEASE_FILE), "utf8"), "utf8");

  console.log(
    `gen-pages: wrote ${pages.length} pages + sitemap.xml + client-policy.json + ` +
      `apps/android/update.json to public/`,
  );
}

// Only run as a script, not when the test imports the builders.
if (process.argv[1] && process.argv[1].endsWith("gen-pages.mjs")) {
  main().catch((err) => {
    console.error("gen-pages failed:", err);
    process.exit(1);
  });
}
