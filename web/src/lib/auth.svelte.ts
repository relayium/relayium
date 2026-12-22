import { forgetAllUploadKeys } from "./upload-keys";
import { setHistoryAccount } from "./device-history.svelte";
import { sweepShares } from "./share-cache";
import { clearHistory } from "./history";
// Session + account state for Relayium, driven by Svelte 5 runes. The LAN transfer
// flow does not depend on this; login only gates future cross-network features.

export interface SessionUser {
  id: string;
  email: string;
  displayName: string;
  hasPassword: boolean;
  // Ways this account can sign in: "password" (if set) + linked OAuth providers
  // ("google"/"apple"). Absent on older responses → treated as empty.
  linkedMethods?: string[];
  // Billing (phase-2, all optional so older mocks/tests without them still
  // typecheck): current plan id ("free" absent a subscription), the raw
  // Stripe subscription status ("", "active", "past_due", "canceled", ...),
  // its current-period end (unix seconds, 0 = none), and whether a Stripe
  // customer exists yet (gates the "Manage billing" button).
  planId?: string;
  subscriptionStatus?: string;
  subscriptionEnd?: number;
  hasBilling?: boolean;
  // Tier a pending period-end downgrade will switch to ("" / absent = none). Lets
  // the pricing UI show a "scheduled downgrade" banner with a cancel action.
  scheduledPlanId?: string;
  scheduledCycle?: string;
  // Billing cycle of the active subscription: "monthly" | "yearly", or ""/absent
  // when unknown (a subscription predating the column). Unknown must NOT be read
  // as monthly — that would offer "switch to yearly" to someone already yearly.
  billingCycle?: string;
  // Which provider the entitlement comes from: "stripe", "apple", "admin",
  // "multiple" (more than one live at once), or ""/absent (none, and what an
  // older server sends). Distinct from hasBilling, which stays "this account
  // has a Stripe customer, so the Billing Portal is reachable": an App Store
  // subscriber is subscribed WITHOUT a portal, and every Stripe management call
  // on their behalf is refused server-side.
  entitlementProvider?: string;
}

let user = $state<SessionUser | null>(null);

const PENDING_LOGOUT = "relayium.pendingLogout";
function pendingOwner(): string {
  try { return localStorage.getItem(PENDING_LOGOUT) ?? ""; } catch { return ""; }
}
let pending = $state(pendingOwner());
let sessionGeneration = 0;
let logoutRequest: Promise<boolean> | undefined;

function setPending(owner: string) {
  pending = owner;
  try {
    if (owner) localStorage.setItem(PENDING_LOGOUT, owner);
    else localStorage.removeItem(PENDING_LOGOUT);
  } catch { /* keep the warning in memory */ }
}

export function session() {
  return { user, logoutPending: !!pending };
}

function clearLocalSession() {
  sessionGeneration++;
  user = null;
  setHistoryAccount("");
  try {
    for (const k of ROLE_KEYS) sessionStorage.removeItem(k);
  } catch { /* private mode */ }
  forgetAllUploadKeys();
  clearHistory();
  void sweepShares(true);
}

if (typeof window !== "undefined") {
  window.addEventListener("storage", (event) => {
    if (event.key !== PENDING_LOGOUT) return;
    pending = pendingOwner();
    if (event.newValue) clearLocalSession();
  });
}

/**
 * 带凭据的 JSON 请求。**永不抛**：请求根本没到服务器（离线 / DNS / CORS）时返回
 * null，调用方一律把它翻译成 `{ ok: false, error: "network" }`——这个区分对表单很
 * 重要，"没发出去" 和 "服务器拒绝了" 要给用户不同的话术。
 *
 * 抽出来之前这段 try/fetch/catch 在本文件里逐字重复了七遍，每一遍都得记得
 * credentials 和 Content-Type 两件事，漏一个就是一次静默的未登录请求。
 */
async function apiSend(path: string, init: RequestInit = {}): Promise<Response | null> {
  try {
    return await fetch(path, {
      credentials: "include",
      ...init,
      headers: init.body ? { "Content-Type": "application/json", ...init.headers } : init.headers,
    });
  } catch {
    return null;
  }
}

/** JSON body 里的 `error` 字段；body 不是 JSON（网关的 HTML 错误页）时给回退值。 */
async function errorCode(res: Response, fallback = "error"): Promise<string> {
  try {
    return ((await res.json()) as { error?: string }).error ?? fallback;
  } catch {
    return fallback; // 非 JSON 响应体
  }
}

export async function refreshSession(): Promise<void> {
  if (pending || logoutRequest) return;
  const gen = sessionGeneration;
  const res = await fetch("/api/me", { credentials: "include" });
  if (gen !== sessionGeneration) return;
  if (res.ok) {
    const body = (await res.json()) as { user: SessionUser };
    if (gen !== sessionGeneration) return;
    user = body.user;
    setHistoryAccount(user?.id ?? "");
  } else {
    user = null;
    setHistoryAccount("");
  }
}

export async function requestMagicLink(
  email: string,
): Promise<{ ok: boolean; error?: string }> {
  const form = new URLSearchParams({ email });
  const res = await apiSend("/api/auth/magic/request", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form.toString(),
  });
  if (!res) return { ok: false, error: "network" };
  // A 429/500 must not read as "link sent" — the caller shows an error instead.
  if (!res.ok) return { ok: false, error: "error" };
  return { ok: true };
}

// Session/role markers stashed by the cross-network flows; cleared on logout so a
// later sign-in doesn't inherit a stale "I minted this code" side.
const ROLE_KEYS = ["relayium_pair_exp"];

// A failed request clears this browser immediately but does not demonstrate
// server revocation. Keep the retry tied to the account that requested it.
export function logout(): Promise<boolean> {
  if (logoutRequest) return logoutRequest;
  const owner = pending || user?.id || "";
  // On retry the cookie might already belong to another account. Do not
  // erase that account's new local data before the server identifies it.
  if (!pending || user) {
    setPending(owner);
    clearLocalSession();
  }
  const gen = sessionGeneration;
  logoutRequest = (async () => {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 10000);
    try {
      const res = await fetch("/api/auth/logout", {
        method: "POST", credentials: "include", signal: controller.signal,
        redirect: "error", headers: owner ? { "X-Relayium-Logout-Owner": owner } : {},
      });
      const ok = res.status === 204 || (res.status === 200 && (await res.json()).status === "ok");
      const changed = res.status === 409 && (await res.text()).trim() === "session changed";
      if (gen === sessionGeneration && pending === owner && (ok || changed)) setPending("");
      return ok;
    } catch { return false; }
    finally { clearTimeout(timeout); }
  })().finally(() => { logoutRequest = undefined; });
  return logoutRequest;
}

export function googleLoginUrl(): string {
  return "/api/auth/google/start";
}

export function appleLoginUrl(): string {
  return "/api/auth/apple/web/start";
}

export interface AuthMethods {
  password: boolean;
  google: boolean;
  apple: boolean;
  magic: boolean;
}

export async function fetchAuthMethods(): Promise<AuthMethods> {
  try {
    const res = await fetch("/api/auth/methods", { credentials: "include" });
    if (res.ok) return (await res.json()) as AuthMethods;
  } catch {
    /* fall through to default */
  }
  return { password: true, google: false, apple: false, magic: false };
}

/**
 * The result of an endpoint that signs the caller in on success.
 *
 * `pendingDeletion` is not an error the server reports as one. The password
 * login, email verification and password reset handlers all answer an account
 * that is scheduled for deletion with HTTP **200**
 * `{"status":"pending_deletion","purgeAfter":…,"reactivateToken":"…"}` and no
 * session cookie (server/account/handlers.go handlePasswordLogin,
 * handleVerifyEmail, handleResetPassword; pinned by deletion_test.go). Reading
 * that 200 as success used to set `user = undefined` and close the dialog with
 * nothing said, throwing away the one thing the person needed: the token that
 * undoes the deletion.
 */
export interface SignInResult {
  ok: boolean;
  pendingDeletion?: boolean;
  reactivateToken?: string;
  error?: string;
}

/** Read a 2xx sign-in answer: a user, or the frozen-account body. Never assigns
 *  anything but a real user object to the session store. */
async function readSignedInBody(res: Response): Promise<SignInResult> {
  let body: { user?: SessionUser; status?: string; reactivateToken?: string } = {};
  try {
    body = (await res.json()) as typeof body;
  } catch {
    return { ok: false, error: "error" }; // a 200 that is not JSON is not a sign-in
  }
  if (body.status === "pending_deletion") {
    return { ok: false, pendingDeletion: true, reactivateToken: body.reactivateToken ?? "" };
  }
  if (pending || logoutRequest || !body.user) return { ok: false, error: "error" };
  sessionGeneration++;
  setPending("");
  user = body.user;
  setHistoryAccount(user?.id ?? "");
  return { ok: true };
}

// Shared shape for endpoints that, on success, receive {user} and set the
// session cookie — verifyEmail/resetPassword today, passwordLogin below.
async function postForUser(
  path: string,
  payload: Record<string, string>,
): Promise<SignInResult> {
  const res = await apiSend(path, { method: "POST", body: JSON.stringify(payload) });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) return readSignedInBody(res);
  return { ok: false, error: await errorCode(res) };
}

// Flat like the rest of this module's result shapes (ok + optional error) —
// `status`/`email` are only populated on success.
export interface RegisterResult {
  ok: boolean;
  status?: "verification_sent";
  email?: string;
  error?: string;
}

// Registration only queues a verification email — the server does NOT set a
// session cookie or return a user, so the caller must show a "check your
// email" state rather than treating this like a login.
export async function register(
  email: string,
  password: string,
  displayName = "",
): Promise<RegisterResult> {
  const res = await apiSend("/api/auth/register", {
    method: "POST",
    body: JSON.stringify({ email, password, displayName }),
  });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) {
    const body = (await res.json()) as { status: "verification_sent"; email: string };
    return { ok: true, status: "verification_sent", email: body.email };
  }
  return { ok: false, error: await errorCode(res) };
}

// Flat like RegisterResult — `unverified`/`email` are only populated when the
// server rejected the login as HTTP 403 email_unverified, distinguishing it
// from a generic "wrong email/password" (401) so the UI can offer a resend.
export interface LoginResult extends SignInResult {
  unverified?: boolean;
  email?: string;
}

export async function passwordLogin(email: string, password: string): Promise<LoginResult> {
  const res = await apiSend("/api/auth/password/login", {
    method: "POST",
    body: JSON.stringify({ email, password }),
  });
  if (!res) return { ok: false, error: "network" };
  // 200 is either a session or the frozen-account body — see SignInResult.
  if (res.ok) return readSignedInBody(res);
  let payload: { error?: string; email?: string } = {};
  try {
    payload = (await res.json()) as { error?: string; email?: string };
  } catch {
    /* non-JSON body */
  }
  // A 403 email_unverified is not a generic auth failure — the UI shows a
  // resend affordance instead of "wrong email/password".
  if (res.status === 403 && payload.error === "email_unverified") {
    return { ok: false, unverified: true, email: payload.email ?? email };
  }
  return { ok: false, error: payload.error ?? "error" };
}

// Verifies the emailed token; on success the server sets the session cookie
// and returns {user}, which updates the current-user store just like
// passwordLogin does.
// verifyEmail confirms the emailed token. password (optional) is the one the user
// chose at signup: presenting it proves they set it, so the server keeps it;
// verifying without it leaves the account passwordless (the pre-hijack defense —
// a victim clicking the link can't activate an attacker's registration password).
export async function verifyEmail(token: string, password = ""): Promise<SignInResult> {
  return postForUser("/api/auth/email/verify", { token, password });
}

/** Result of spending an emailed sign-in link. */
export interface MagicResult {
  ok: boolean;
  /** The account is scheduled for deletion: no session was issued, but a fresh
   *  reactivate token came back so the user can undo it. */
  pendingDeletion?: boolean;
  reactivateToken?: string;
  error?: string;
}

/**
 * 花掉邮件里的登录令牌。**只能由一次真实点击触发。**
 *
 * 邮件里的链接指向 GET /api/auth/magic/verify，那个 GET 只把浏览器重定向到本页、
 * 不碰令牌；真正消费它的是这里的 POST。这个分工是有意的：企业邮件网关会在投递前
 * 预取邮件里的每个链接，如果 GET 就消费，用户点开时永远看到"链接已过期"，而那张
 * 30 天的会话 cookie 已经发给扫描器了。
 *
 * 所以**不要**在页面挂载时自动调用它——那等于把防线又搬回 GET 上。
 */
export async function completeMagicLink(token: string): Promise<MagicResult> {
  const res = await apiSend("/api/auth/magic/verify", { method: "POST", body: JSON.stringify({ token }) });
  if (!res) return { ok: false, error: "network" };
  if (!res.ok) return { ok: false, error: await errorCode(res) };
  const body = (await res.json()) as { status?: string; reactivateToken?: string };
  if (body.status === "pending_deletion") {
    return { ok: false, pendingDeletion: true, reactivateToken: body.reactivateToken };
  }
  // 服务端只回 {status:"ok"} 并种下 cookie，用户信息另外拉一次。
  await refreshSession();
  return { ok: true };
}

// Fire-and-forget resend; the server always answers 200 (anti-enumeration —
// it does not reveal whether the address exists or is already verified).
export async function resendVerification(email: string): Promise<void> {
  // best-effort; the caller shows a generic "check your email" regardless
  await apiSend("/api/auth/email/resend", { method: "POST", body: JSON.stringify({ email }) });
}

// Fire-and-forget forgot-password request; the server always answers 200 for
// the same anti-enumeration reason as resendVerification.
export async function forgotPassword(email: string): Promise<void> {
  await apiSend("/api/auth/password/forgot", { method: "POST", body: JSON.stringify({ email }) }); // best-effort
}

// On success the server sets the session cookie and returns {user}; update
// the current-user store just like passwordLogin/verifyEmail do.
// A frozen account comes back as `pendingDeletion` (HTTP 200, no cookie) and
// the password is NOT changed — handleResetPassword checks the deletion state
// before it mutates anything.
export async function resetPassword(
  token: string,
  newPassword: string,
): Promise<SignInResult> {
  return postForUser("/api/auth/password/reset", { token, newPassword });
}

export async function changePassword(
  currentPassword: string,
  newPassword: string,
): Promise<{ ok: boolean; error?: string }> {
  const res = await apiSend("/api/auth/password/change", {
    method: "POST",
    body: JSON.stringify({ currentPassword, newPassword }),
  });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) {
    if (user) user = { ...user, hasPassword: true };
    return { ok: true };
  }
  const code = await errorCode(res);
  // Two different 401s share this endpoint: a JSON `current password incorrect`
  // from handleChangePassword, and RequireAuth's plain-text `unauthorized` when
  // the browser session has expired or was revoked. Only the first is about
  // what the person typed.
  if (res.status === 401 && code !== "current password incorrect") return { ok: false, error: "signed_out" };
  return { ok: false, error: code };
}

export async function requestFirstPasswordProof(): Promise<{ ok: boolean; error?: string }> {
  const res = await apiSend("/api/auth/password/set/request", { method: "POST" });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) return { ok: true };
  return { ok: false, error: await errorCode(res) };
}

export async function setFirstPassword(
  token: string,
  newPassword: string,
): Promise<{ ok: boolean; error?: string }> {
  const res = await apiSend("/api/auth/password/set/confirm", {
    method: "POST",
    body: JSON.stringify({ token, newPassword }),
  });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) {
    if (user) user = { ...user, hasPassword: true };
    return { ok: true };
  }
  const code = await errorCode(res);
  if (res.status === 401) return { ok: false, error: "signed_out" };
  return { ok: false, error: code };
}

/**
 * Spend an emailed account-deletion link (`/account/delete/confirm?token=…`,
 * server/account/deletion.go RequestAccountDeletion). **Only ever call this from
 * a real button press**: mail gateways prefetch links, and a page that confirmed
 * on load would let a scanner delete somebody's account.
 *
 * POST /api/account/delete/confirm answers 200 `{status:"ok"}` both when it
 * scheduled the deletion and when the account was already scheduled (a second
 * unused link — the server treats that as an idempotent no-op), and 400
 * `{error:"invalid_or_expired_token"}` for an expired, already-used or unknown
 * link. On success every session of the account has been deleted, this
 * browser's included, so the session store is refreshed to signed-out.
 */
export async function confirmAccountDeletion(token: string): Promise<{ ok: boolean; error?: string }> {
  const res = await apiSend("/api/account/delete/confirm", { method: "POST", body: JSON.stringify({ token }) });
  if (!res) return { ok: false, error: "network" };
  if (!res.ok) return { ok: false, error: await errorCode(res) };
  await refreshSession().catch(() => { user = null; setHistoryAccount(""); });
  return { ok: true };
}

// A reactivate token handed back by a frozen sign-in on another page
// (MagicLink, VerifyEmail, ResetPassword), waiting for /account/reactivate to
// pick it up. Memory only: it must not travel in a URL, and the page it is for
// is one in-app navigation away. Not reactive — the page reads it once, on mount.
let reactivationOffer = "";

/** Hand a reactivate token to the /account/reactivate page, then navigate there. */
export function offerReactivation(token: string): void {
  reactivationOffer = token;
}

/** Read and clear the pending offer ("" when there is none). */
export function takeReactivationOffer(): string {
  const tok = reactivationOffer;
  reactivationOffer = "";
  return tok;
}

/**
 * Spend a reactivation link (`/account/reactivate?token=…`, deletion.go
 * reactivateLink) or a reactivate token handed back by a frozen sign-in. Same
 * rule: a button press only — this call mints a session.
 *
 * POST /api/account/reactivate answers 200 with `{user}` and a session cookie
 * (handleReactivate), and 400 `{error:"invalid_or_expired_token"}` for an
 * expired or used token AND for an account that is no longer pending deletion
 * — the server deliberately does not say which.
 */
export async function reactivateAccount(token: string): Promise<SignInResult> {
  const res = await apiSend("/api/account/reactivate", { method: "POST", body: JSON.stringify({ token }) });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) return readSignedInBody(res);
  return { ok: false, error: await errorCode(res) };
}

/** Remove a linked OAuth provider from the current account. The server refuses
 *  (409) to remove the last remaining login method. On success the returned
 *  linkedMethods are folded back into the session so the UI updates live. */
export async function unlinkIdentity(
  provider: string,
): Promise<{ ok: boolean; error?: string }> {
  const res = await apiSend(`/api/auth/identities/${provider}`, { method: "DELETE" });
  if (!res) return { ok: false, error: "network" };
  if (res.ok) {
    try {
      const body = (await res.json()) as { linkedMethods?: string[] };
      if (user && body.linkedMethods) user = { ...user, linkedMethods: body.linkedMethods };
    } catch {
      /* non-JSON body — leave session as-is; a refresh will reconcile */
    }
    return { ok: true };
  }
  if (res.status === 409) return { ok: false, error: "last_login_method" };
  return { ok: false, error: "error" };
}

const DEVICE_KEY = "relayium_device_id";

// localStorage throws outright in Safari private mode (and when storage is
// blocked by policy), so every access in this codebase is guarded — this one was
// the exception, and it sits on the login path. A fresh id per call is a fine
// degradation: the id only labels a session, it doesn't authenticate anything.
export function localDeviceId(): string {
  try {
    let id = localStorage.getItem(DEVICE_KEY);
    if (!id) {
      id = crypto.randomUUID();
      localStorage.setItem(DEVICE_KEY, id);
    }
    return id;
  } catch {
    return crypto.randomUUID();
  }
}
