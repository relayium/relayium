// Minimal client-side router for the Relayium SPA, driven by Svelte 5 runes.
// Three pages: the LAN transfer page (default, "/"), the realtime cross-network
// page ("/cross-network"), and the async stored-transfer page ("/offline-transfer").
// A pairing code in the URL fragment (#c=<code>) always implies the cross-network
// page so a join link lands the recipient correctly.

import { parseCodeParam, CROSS_PATH, DOWNLOAD_PREFIX } from "./transfer-link";
import { clearRoom } from "./room.svelte";

export type Route = "lan" | "cross" | "offline" | "collect" | "receive" | "download" | "me" | "cli" | "apps" | "device-inbox" | "pricing" | "verify-email" | "reset-password" | "set-password" | "magic-link" | "account-delete" | "account-reactivate";

/** Path of the LAN / same-network transfer page. It is the site root, so this
 *  constant exists to name it rather than to compute it: copy that links the
 *  three transfer modes side by side should not spell one of them as a bare
 *  string while the other two are constants. */
export const LAN_PATH = "/";

/** Personal center path. Login-gated page; not part of the transfer flows. */
export const ME_PATH = "/me";

/** CLI docs page (static content; not a transfer flow). */
export const CLI_PATH = "/cli";

/** Apps / downloads hub: web, CLI, and (coming soon) native macOS/iOS. Marketing page. */
export const APPS_PATH = "/apps";

/** Device Inbox: the public entry point for "browser → a folder on a machine I
 *  own". A first-class destination alongside the other five (PRD §12), not a
 *  page hidden behind a device card, so it is a real route with a real nav link.
 *  English-only, like /cli and /pricing — see page-meta.ts's CLUSTERED_PATHS for
 *  why a localized alternate that 404s is worse than none. */
export const DEVICE_INBOX_PATH = "/device-inbox";

/** Pricing / plans page (public marketing + in-app upgrade/downgrade). */
export const PRICING_PATH = "/pricing";

/** Path of the async stored-transfer page (login-gated; the paid tier lives here). */
export const OFFLINE_PATH = "/offline-transfer";

/** Email-verification landing page. The backend's verification email links here
 *  with ?token=<t>; not part of the transfer flows. */
export const VERIFY_EMAIL_PATH = "/verify-email";

/** Password-reset landing page. The backend's reset email links here with
 *  #token=<t>; not part of the transfer flows. */
export const RESET_PASSWORD_PATH = "/reset-password";
export const SET_PASSWORD_PATH = "/set-password";

/** Sign-in-link landing page. The emailed link hits GET /api/auth/magic/verify,
 *  which only redirects here — the token is spent by a POST from this page, on a
 *  click. That is what stops a mail gateway's prefetch from burning the link and
 *  collecting the session cookie (see handleMagicVerifyRedirect). Must match
 *  magicLinkPath in server/account/handlers.go. */
export const MAGIC_PATH = "/magic-link";

/** Account-deletion confirmation landing. The deletion-request email links
 *  here with ?token=<t>; the page spends it only on a button press. Must match
 *  RequestAccountDeletion's link in server/account/deletion.go (router.test.ts
 *  reads that file). */
export const ACCOUNT_DELETE_PATH = "/account/delete/confirm";

/** Reactivation landing. The "deletion scheduled" and pre-purge reminder emails
 *  link here with ?token=<t>. Must match reactivateLink in
 *  server/account/deletion.go (router.test.ts reads that file). */
export const ACCOUNT_REACTIVATE_PATH = "/account/reactivate";

export { CROSS_PATH };

/** True for the fragment the server's frozen-account OAuth callbacks redirect
 *  to: `/#account=pending_deletion&token=<t>` (server/account/oauth.go and
 *  apple_web.go). That lands on "/", where no page used to read it — the home
 *  route does not mount the account control — so the reactivate offer was
 *  silently lost. It now opens the reactivation page, which reads and scrubs
 *  the fragment. */
export function isReactivateFragment(hash: string): boolean {
  if (!hash.startsWith("#")) return false;
  const params = new URLSearchParams(hash.slice(1));
  return params.get("account") === "pending_deletion" && !!params.get("token");
}

/** Pure mapping from a location to a route. Safe to unit-test without a DOM. */
export function routeFromLocation(pathname: string, hash: string): Route {
  if (pathname === "/collect") return "collect";
  if (pathname === "/receive" || /^\/receive\/[0-9a-f]{32}$/.test(pathname)) return "receive";
  if (downloadId(pathname)) return "download";
  if (isReactivateFragment(hash)) return "account-reactivate";
  if (parseCodeParam(hash)) return "cross";
  if (pathname === CROSS_PATH) return "cross";
  if (pathname === OFFLINE_PATH) return "offline";
  if (pathname === ME_PATH) return "me";
  if (pathname === CLI_PATH) return "cli";
  if (pathname === APPS_PATH) return "apps";
  if (pathname === DEVICE_INBOX_PATH) return "device-inbox";
  if (pathname === PRICING_PATH) return "pricing";
  if (pathname === VERIFY_EMAIL_PATH) return "verify-email";
  if (pathname === RESET_PASSWORD_PATH) return "reset-password";
  if (pathname === SET_PASSWORD_PATH) return "set-password";
  if (pathname === MAGIC_PATH) return "magic-link";
  if (pathname === ACCOUNT_DELETE_PATH) return "account-delete";
  if (pathname === ACCOUNT_REACTIVATE_PATH) return "account-reactivate";
  return "lan";
}

/** Extract the file id from a /d/<id> path, or "" when not a download path. */
export function downloadId(pathname: string): string {
  return pathname.startsWith(DOWNLOAD_PREFIX)
    ? pathname.slice(DOWNLOAD_PREFIX.length)
    : "";
}

let route = $state<Route>("lan");

export function currentRoute(): Route {
  return route;
}

/** Read the live browser location into the reactive route (use on load + popstate). */
export function syncRouteFromLocation(): void {
  route = routeFromLocation(location.pathname, location.hash);
}

// Optional guard consulted before a navigation that would tear down room-scoped
// state (and thus abort an in-flight transfer). Returns true to proceed, false to
// cancel. App registers one that confirms before interrupting an active transfer.
//
// A guard may also answer with a PROMISE, which is what lets the confirmation be
// an in-app dialog instead of window.confirm(). The synchronous shape is kept —
// and kept synchronous end to end — on purpose: making every navigation await
// would defer the route change by a microtask for the overwhelmingly common case
// of no guard at all, for the benefit of the one case that has a question to ask.
type NavVerdict = boolean | Promise<boolean>;
let navGuard: (() => NavVerdict) | null = null;
export function setNavGuard(g: (() => NavVerdict) | null): void {
  navGuard = g;
}

// The only fragment shape navigate() will carry: "#" plus a plain element id.
// It is appended to a pathname this file chose, so the allowlist is what keeps
// the parameter from becoming a way to push an arbitrary URL — no "/", "?" or
// second "#" to change the path or query, and no "=" so it can never spell a
// pairing code ("#c=<code>"), which routeFromLocation reads as "cross" whatever
// the path says.
const FRAGMENT_RE = /^#[A-Za-z0-9_-]+$/;

/** Switch tabs without reloading: drop any active code room, rewrite the URL,
 *  and update the route. Clearing the room makes App's effect reconnect the
 *  signaling socket to the room-less (LAN) endpoint, so no page reload is needed.
 *
 *  `fragment` ("#compare") names a place on the target page. It is part of the
 *  navigation rather than something the caller adds afterwards because a caller
 *  cannot know when "afterwards" is: a guard that answers with a promise commits
 *  long after this function has returned. It is written in the same history
 *  entry as the path, exactly when the navigation commits and never otherwise —
 *  a declined, discarded or no-op navigation leaves the current entry's URL
 *  alone. Anything that is not a plain "#id" is dropped and the navigation goes
 *  ahead without it. */
export function navigate(r: Route, fragment = ""): void {
  if (r === route) return; // already on this tab — don't tear down the room / abort a transfer
  const hash = FRAGMENT_RE.test(fragment) ? fragment : "";
  if (!navGuard) return commitNavigation(r, hash);
  const verdict = navGuard();
  if (verdict === false) return; // e.g. user declined the "interrupt transfer?" confirm
  if (verdict === true) return commitNavigation(r, hash);
  // A pending question. Nothing is torn down until it is answered, so a user who
  // cancels keeps the transfer they were asked about.
  //
  // `from` is what makes a late answer safe. An awaited guard means arbitrary
  // time passes between the click and the answer, and a popstate or a second
  // navigation can land in between — at which point this answer is about a
  // question the user has already moved on from, and acting on it would yank
  // them off the page they are now on.
  const from = route;
  void verdict.then((ok) => {
    if (ok && route === from) commitNavigation(r, hash);
  });
}

/** The navigation itself, once nothing stands in its way. `hash` is "" or an
 *  already-validated fragment.
 *
 *  The URL is written BEFORE the route flips. A page that reads `location.hash`
 *  as it mounts (CrossPage's `#compare`) mounts because of that flip, so it must
 *  find the hash already there. */
function commitNavigation(r: Route, hash: string): void {
  if (r === route) return;
  const pathname =
    r === "cross" ? CROSS_PATH
    : r === "offline" ? OFFLINE_PATH
    : r === "collect" ? "/collect"
    : r === "me" ? ME_PATH
    : r === "cli" ? CLI_PATH
    : r === "apps" ? APPS_PATH
    : r === "device-inbox" ? DEVICE_INBOX_PATH
    : r === "pricing" ? PRICING_PATH
    : r === "verify-email" ? VERIFY_EMAIL_PATH
    : r === "reset-password" ? RESET_PASSWORD_PATH
    : r === "set-password" ? SET_PASSWORD_PATH
    : r === "magic-link" ? MAGIC_PATH
    : r === "account-delete" ? ACCOUNT_DELETE_PATH
    : r === "account-reactivate" ? ACCOUNT_REACTIVATE_PATH
    : LAN_PATH;
  clearRoom(); // leaving a 2-peer code room rebinds the socket via App's effect
  history.pushState({}, "", pathname + hash);
  route = r;
}
