<script lang="ts">
  import CollectionMailbox from "./CollectionMailbox.svelte";
  import { trapFocus } from "./focus-trap";
  import { onMount } from "svelte";
  import {
    session, refreshSession, logout, localDeviceId,
    googleLoginUrl, appleLoginUrl, requestMagicLink,
    register, passwordLogin, fetchAuthMethods, changePassword, type AuthMethods,
    resendVerification, forgotPassword, unlinkIdentity, reactivateAccount, requestFirstPasswordProof,
  } from "./auth.svelte";
  import { lang, messages, type Messages } from "./i18n.svelte";
  import { loginIntent } from "./login.svelte";
  import { navigate } from "./router.svelte";
  import Icon from "./Icon.svelte";
  import Pricing from "./Pricing.svelte";

  const t = $derived<Messages>(messages[lang()]);

  let { open = $bindable(false), embedded = false, quick = false }: {
    open?: boolean; embedded?: boolean; quick?: boolean;
  } = $props();
  let email = $state("");
  let password = $state("");
  let mode = $state<"login" | "register" | "forgot">("login");
  let error = $state("");
  let submitting = $state(false); // in-flight guard for the password login/register form
  let methods = $state<AuthMethods>({ password: true, google: false, apple: false, magic: false });

  // Register no longer logs the user in — it only queues a verification email —
  // so a successful register switches the form to this "check your email" panel.
  let registeredEmail = $state("");
  // Set when passwordLogin comes back {unverified:true}; shows an inline resend
  // notice instead of the generic wrong-email/password error.
  let unverifiedEmail = $state("");
  // Shared by both resend affordances above (they're never shown at once).
  let resendDisabled = $state(false);
  let resendAck = $state(false);

  // Forgot-password panel state.
  let forgotBusy = $state(false);
  let forgotSent = $state(false);

  /**
   * The dialog's accessible name, following the SAME branch order the template
   * uses below. Kept next to the state it reads rather than inlined in the
   * markup so the two orders cannot silently diverge — if a new submode is added
   * to the template and not here, the dialog starts lying about what it is.
   */
  const dialogName = $derived(
    session().user ? t.account.panel
    : registeredEmail ? t.account.verifyPanel
    : mode === "forgot" ? t.account.forgotPanel
    : mode === "register" ? t.account.createAccount
    : t.account.signIn,
  );

  // Do not carry secrets or form state from one owner to the next.
  const ownerID = $derived(session().user?.id);
  $effect(() => {
    void ownerID;
    password = ""; curPw = ""; newPw = ""; confirmPw = ""; email = "";
    pwOpen = false; pwDone = false; pwError = ""; proofSent = false;
    showPricing = false; portalError = ""; unlinkErr = "";
    mode = "login"; forgotSent = false; registeredEmail = ""; magicSent = false;
    pendingInDialog = false; reactivateToken = ""; error = "";
  });

  // magic-link 备用入口（仅当后端开启）
  let magicSent = $state(false);
  let magicBusy = $state(false);

  // Billing (phase-2): checkout-return banner (?billing=success|cancel), the
  // inline-Pricing toggle for free users, and the manage-billing portal button.
  let billingBanner = $state<"success" | "cancel" | "">("");
  let showPricing = $state(false);
  let portalBusy = $state(false);
  let portalError = $state("");

  // Frozen-account reactivation: a frozen-login attempt (Google/Apple/magic
  // link on a pending-deletion account) redirects to
  // `/#account=pending_deletion&token=<t>`. The token is in the URL FRAGMENT,
  // never the query, so it is not sent to the server (access logs) or in a
  // Referer header. We read it, scrub the fragment from the URL, and offer a
  // one-click reactivate.
  let reactivateToken = $state("");
  // A password sign-in found the account scheduled for deletion (HTTP 200
  // pending_deletion). Shown inside the dialog, beside a Reactivate button that
  // spends `reactivateToken` — the page banner below the dialog is covered by
  // its backdrop while the dialog is open.
  let pendingInDialog = $state(false);
  let reactivateBusy = $state(false);
  let reactivateError = $state("");

  // 改密表单
  let pwOpen = $state(false);
  let curPw = $state("");
  let newPw = $state("");
  let confirmPw = $state("");
  let pwError = $state("");
  let pwDone = $state(false);

  $effect(() => {
    if (!open) {
      pwOpen = false;
      pwError = "";
      curPw = "";
      newPw = "";
      confirmPw = "";
      mode = "login";
      error = "";
      registeredEmail = "";
      unverifiedEmail = "";
      pendingInDialog = false; // the page banner keeps the reactivate offer
      resendDisabled = false;
      resendAck = false;
      forgotBusy = false;
      forgotSent = false;
    }
  });

  // Honour the panel the opener asked for. Read separately from the reset effect
  // above so it runs on the OPEN edge, after that one has cleared `mode` back to
  // "login" on the previous close. Only `open` and the intent are read, so a user
  // who switches to "Create an account" inside the modal is not yanked back.
  $effect(() => {
    if (open) mode = loginIntent();
  });

  let pwBusy = $state(false);
  let proofBusy = $state(false);
  let proofSent = $state(false);

  // Linked-login-method management (unlink an OAuth provider).
  let unlinkErr = $state("");
  const provLabel = (p: string) => p.charAt(0).toUpperCase() + p.slice(1);
  async function doUnlink(provider: string) {
    unlinkErr = "";
    const res = await unlinkIdentity(provider);
    if (!res.ok) unlinkErr = res.error === "last_login_method" ? t.account.errLastMethod : t.account.errNetwork;
  }

  // POST /api/auth/password/change (handlers.go handleChangePassword). Nothing
  // here may fall back to errLogin: the person is already signed in, and "wrong
  // email or password" is false for every code this endpoint can send except
  // the one it has its own sentence for.
  //   401 current password incorrect → errCurrentWrong
  //   400 password too short          → errTooShort
  //   400 password_too_long (>72 B)   → errTooLong
  //   401 text `unauthorized`         → errSessionExpired ("signed_out", see changePassword)
  //   500 / non-JSON / unknown        → errUnrecognised
  function mapPwError(code?: string): string {
    if (code === "current password incorrect") return t.account.errCurrentWrong;
    if (code === "password too short") return t.account.errTooShort;
    if (code === "password_too_long") return t.account.errTooLong;
    if (code === "signed_out") return t.account.errSessionExpired;
    if (code === "network") return t.account.errNetwork;
    return t.account.errUnrecognised;
  }

  async function onChangePassword() {
    if (pwBusy) return;
    pwError = "";
    pwDone = false;
    if (newPw.length < 8) { pwError = t.account.errTooShort; return; }
    if (newPw !== confirmPw) { pwError = t.account.errMismatch; return; }
    pwBusy = true;
    try {
      const res = await changePassword(curPw, newPw);
      if (res.ok) {
        pwDone = true;
        curPw = ""; newPw = ""; confirmPw = "";
        pwOpen = false;
      } else {
        pwError = mapPwError(res.error);
      }
    } finally {
      pwBusy = false;
    }
  }

  async function requestPasswordProof() {
    if (proofBusy) return;
    proofBusy = true; pwError = "";
    const res = await requestFirstPasswordProof();
    proofBusy = false;
    if (res.ok) proofSent = true;
    else pwError = mapPwError(res.error);
  }

  async function claimDevice() {
    try {
      await fetch("/api/devices", {
        method: "POST",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id: localDeviceId(), name: navigator.platform || "device" }),
      });
    } catch { /* non-fatal */ }
  }

  // Stripe Checkout redirects back to `${BASE_URL}/me?billing=success|cancel`
  // (see server billing.go's SuccessURL/CancelURL). This runs in Account,
  // mounted inline on /me and in the other gated routes’ navigation. Show a
  // one-shot banner and strip just that param — mirrors share-target.ts's
  // clean-but-keep-other-params approach — so a refresh doesn't re-show it.
  function consumeBillingReturn() {
    const params = new URLSearchParams(location.search);
    const val = params.get("billing");
    if (val !== "success" && val !== "cancel") return;
    billingBanner = val;
    params.delete("billing");
    const qs = params.toString();
    history.replaceState(null, "", location.pathname + (qs ? `?${qs}` : "") + location.hash);
  }

  // Read the reactivate token from the URL fragment and scrub it immediately.
  // The fragment already keeps it out of server logs / Referer; the scrub
  // (dropping location.hash) also keeps it out of history and bookmarks — the
  // one vector a fragment doesn't close by itself.
  function consumeReactivateReturn() {
    if (!location.hash) return;
    const params = new URLSearchParams(location.hash.slice(1));
    if (params.get("account") !== "pending_deletion") return;
    const token = params.get("token") ?? "";
    history.replaceState(null, "", location.pathname + location.search);
    if (token) reactivateToken = token;
  }

  async function onReactivate() {
    if (reactivateBusy || !reactivateToken) return;
    reactivateBusy = true;
    reactivateError = "";
    try {
      const res = await reactivateAccount(reactivateToken);
      if (!res.ok) {
        reactivateError = t.account.reactivateError;
        return;
      }
      reactivateToken = ""; // consumed — the endpoint also cleared the deletion + set a session cookie
      pendingInDialog = false;
      await refreshSession();
      if (session().user) claimDevice();
    } catch {
      reactivateError = t.account.reactivateError;
    } finally {
      reactivateBusy = false;
    }
  }

  onMount(() => {
    const retry = () => { if (session().logoutPending) void onLogout(); };
    window.addEventListener("online", retry);
    if (navigator.onLine) retry();
    return () => window.removeEventListener("online", retry);
  });

  onMount(async () => {
    consumeBillingReturn();
    consumeReactivateReturn();
    if (embedded) {
      const url = new URL(location.href);
      if (url.searchParams.get("login") === "error") {
        error = t.account.providerFailed;
        url.searchParams.delete("login");
        history.replaceState(history.state, "", url.pathname + url.search + url.hash);
      }
    }
    methods = await fetchAuthMethods();
    // The account page resolves the session before mounting this panel.
    if (!embedded) await refreshSession().catch(() => {});
    if (session().user) claimDevice();
  });

  function planLabel(id?: string): string {
    const p = id || "free";
    return p.charAt(0).toUpperCase() + p.slice(1);
  }

  // Which provider owns the entitlement; "" for a free account and for any
  // server that predates the field. See Pricing.svelte for why an entitlement
  // Stripe does not solely own gets a note here rather than any billing action.
  const entitlementProvider = $derived(session().user?.entitlementProvider ?? "");
  const managedElsewhere = $derived(
    entitlementProvider === "apple" || entitlementProvider === "multiple",
  );

  async function onManageBilling() {
    if (portalBusy) return;
    portalError = "";
    portalBusy = true;
    try {
      const res = await fetch("/api/billing/portal", { method: "POST", credentials: "include" });
      if (!res.ok) {
        portalError = t.billing.portalError;
        return;
      }
      const data = (await res.json()) as { url?: string };
      if (data.url) {
        location.href = data.url;
      } else {
        portalError = t.billing.portalError;
      }
    } catch {
      portalError = t.billing.portalError;
    } finally {
      portalBusy = false;
    }
  }

  /**
   * A server error code to the sentence that says it.
   *
   * The account endpoints emit fourteen codes. This knew four, and everything
   * else fell through to `errLogin` — "wrong email or password", a specific
   * claim about something the person can retype.
   *
   * The worst of those was the throttle. A locked-out sign-in answers 429, the
   * screen said the password was wrong, and retyping the correct one is exactly
   * what keeps the lockout alive: the app was telling somebody to do the one
   * thing that prolongs the problem.
   *
   * Two of the codes below already had their own sentence in this catalogue and
   * were simply never wired — `current password incorrect` and
   * `account_pending_deletion`, the latter handled on the magic-link path and
   * not this one. The rest take macOS's wording rather than a second phrasing
   * of the same idea.
   *
   * The fallback no longer names the credentials. An unrecognised code is a
   * thing this build does not understand, and saying so is the only honest
   * option — the same treatment five Windows catch-alls got on 2026-09-12.
   */
  function mapError(code?: string): string {
    if (code === "password too short") return t.account.errTooShort;
    if (code === "email already registered") return t.account.errEmailTaken;
    if (code === "invalid credentials") return t.account.errLogin;
    if (code === "network") return t.account.errNetwork;
    if (code === "too many attempts, try again later") return t.account.errRateLimited;
    if (code === "too many requests") return t.account.errRateLimited;
    if (code === "current password incorrect") return t.account.errCurrentWrong;
    // Only POST /api/auth/register sends this code (409). Sign-in reports the
    // same state as a 200 body instead — see the pendingDeletion branch below.
    if (code === "account_pending_deletion") return t.account.errRegisterPendingDeletion;
    if (code === "password_too_long") return t.account.errTooLong;
    if (code === "invalid_email") return t.account.errEmailInvalid;
    return t.account.errUnrecognised;
  }

  async function onSubmit() {
    if (submitting) return; // guard against double-submit while a request is in flight
    error = "";
    unverifiedEmail = "";
    pendingInDialog = false;
    if (!email || !password) return;
    submitting = true;
    try {
      if (mode === "register") {
        const res = await register(email, password);
        if (res.ok) {
          // No session is created on register — show the "check your email"
          // panel instead of logging the user in.
          registeredEmail = res.email ?? email;
          password = "";
        } else {
          error = mapError(res.error);
        }
      } else {
        const res = await passwordLogin(email, password);
        if (res.ok) {
          open = false;
          password = "";
          claimDevice();
        } else if (res.unverified) {
          unverifiedEmail = res.email ?? email;
        } else if (res.pendingDeletion) {
          // Correct password, account scheduled for deletion: HTTP 200 with no
          // session and a fresh reactivate token. Say so and offer the undo —
          // in the dialog, where the person is looking, and in the page banner
          // that stays after the dialog closes.
          password = "";
          pendingInDialog = true;
          if (res.reactivateToken) reactivateToken = res.reactivateToken;
        } else {
          error = mapError(res.error);
        }
      }
    } finally {
      submitting = false;
    }
  }

  // Shared by the register-success panel and the inline unverified-login
  // notice — both call resendVerification and disable their button for ~30s.
  async function onResend(target: string) {
    if (resendDisabled || !target) return;
    resendDisabled = true;
    resendAck = true;
    try {
      await resendVerification(target);
    } finally {
      setTimeout(() => { resendDisabled = false; }, 30_000);
    }
  }

  async function onForgot() {
    if (forgotBusy || !email) return;
    forgotBusy = true;
    try {
      await forgotPassword(email);
    } finally {
      // Always show the neutral message — never reveal whether the account exists.
      forgotSent = true;
      forgotBusy = false;
    }
  }

  async function onSendLink() {
    if (!email || magicBusy) return;
    error = "";
    magicBusy = true;
    try {
      const res = await requestMagicLink(email);
      if (res.ok) magicSent = true;
      else error = mapError(res.error);
    } finally {
      magicBusy = false;
    }
  }

  let signingOut = $state(false);
  async function onLogout() {
    if (signingOut) return;
    signingOut = true;
    open = false;
    try { await logout(); } finally { signingOut = false; }
  }

  // Focus the field the moment it mounts (modal opened) so keyboard users land in
  // the form without a stray Tab. An action avoids Svelte's autofocus a11y warning.
  function focusOnMount(node: HTMLElement) {
    if (!embedded) node.focus();
  }
</script>

<svelte:window onkeydown={(e) => { if (e.key === "Escape" && open) open = false; }} />

<div class="account">
  {#if session().logoutPending}
    <div class="billing-toast logout-notice" role="alert">
      {signingOut ? t.account.signingOut : t.account.logoutPending}
      {#if !signingOut}<button class="btn btn-ghost" onclick={onLogout}>{t.account.retryLogout}</button>{/if}
    </div>
  {/if}
  {#if billingBanner}
    <div class="billing-toast" class:cancel={billingBanner === "cancel"}>
      <span>{billingBanner === "success" ? t.billing.checkoutSuccess : t.billing.checkoutCanceled}</span>
      <button type="button" class="toast-close" aria-label={t.close} onclick={() => (billingBanner = "")}><Icon name="close" size={12} /></button>
    </div>
  {/if}
  {#if reactivateToken && !(embedded && pendingInDialog)}
    <div class="billing-toast reactivate-toast">
      <span>{reactivateError || t.account.pendingDeletion}</span>
      <button type="button" class="reactivate-btn" onclick={onReactivate} disabled={reactivateBusy}>
        {t.account.reactivate}
      </button>
      <button type="button" class="toast-close" aria-label={t.close} onclick={() => { reactivateToken = ""; reactivateError = ""; }}><Icon name="close" size={12} /></button>
    </div>
  {/if}
  {#if embedded}
    {#if session().user}
      <div class="identity">
        <strong class="address">{session().user!.email}</strong>
        <button type="button" class="btn btn-ghost" onclick={onLogout}>{t.account.signOut}</button>
      </div>
      <details class="account-settings">
        <summary>{t.account.settings}</summary>
        {@render panel()}
      </details>
    {:else if !session().logoutPending}
      <section class="sign-in-card" aria-label={dialogName}>
        <h2>{dialogName}</h2>
        <p class="hint">{t.me.loginRequired}</p>
        {@render panel()}
      </section>
    {/if}
  {:else if session().user}
    <button class="acct-btn" onclick={() => (open = !open)}
            aria-label={quick ? t.account.settings : undefined} title={quick ? t.account.settings : undefined}>
      {#if quick}
        <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
          <path d="M4 7h4m4 0h8M4 17h8m4 0h4" /><circle cx="10" cy="7" r="2" /><circle cx="14" cy="17" r="2" />
        </svg>
      {:else}{session().user!.email}{/if}
    </button>
  {:else}
    <button class="acct-btn" disabled={session().logoutPending} onclick={() => (open = !open)}>{t.account.signIn}</button>
  {/if}

  {#if !embedded && open && !session().logoutPending}
    <button type="button" class="backdrop" aria-label={t.close} onclick={() => (open = false)}></button>
    <!-- One dialog element, five real submodes. The name follows whichever is on
         screen, in the same branch order the template renders them — a fixed
         label would announce "Account" to somebody being asked to verify an
         email or reset a password. -->
    <div class="modal" role="dialog" aria-modal="true" aria-label={dialogName} use:trapFocus>
      <button class="close-x" onclick={() => (open = false)} aria-label={t.close}><Icon name="close" size={16} /></button>
      {@render panel()}
    </div>
  {/if}

  {#snippet panel()}
      {#if session().user}
        <div class="menu">
          {#if !embedded}<div class="who">{t.account.signedInAs(session().user!.email)}</div>{/if}

          {#key session().user!.id}
            <CollectionMailbox owner={session().user!.id} loginEmail={session().user!.email}
              reviewAgreement={() => { open = false; navigate("collect"); }} />
          {/key}
          <div class="billing-section">
            <p class="hint plan-line">
              {t.billing.currentPlan}: {planLabel(session().user!.planId)}
              {#if session().user!.subscriptionStatus}<span class="sub-status"> · {session().user!.subscriptionStatus}</span>{/if}
            </p>
            <!-- An entitlement bought elsewhere is shown as what it is. It
                 comes BEFORE hasBilling because the two are independent: an App
                 Store subscriber has no Stripe customer (so no portal), and a
                 subscriber with BOTH has a portal that would only ever cancel
                 half of what they are paying for. Either way, "Upgrade" here
                 would be an invitation to pay a second time. -->
            {#if managedElsewhere}
              <p class="hint" data-testid="account-managed-elsewhere">
                {entitlementProvider === "multiple" ? t.billing.multipleProvidersNote : t.billing.appleManagedNote}
              </p>
            {:else if session().user!.hasBilling}
              <button class="btn btn-ghost" onclick={() => { open = false; navigate("pricing"); }}>{t.billing.upgrade}</button>
              <button class="btn btn-ghost" disabled={portalBusy} onclick={onManageBilling}>{t.billing.manageBilling}</button>
              <!-- Standalone cancel link (same portal), shown when a live sub exists. -->
              {#if session().user!.subscriptionStatus && session().user!.subscriptionStatus !== "canceled"}
                <button type="button" class="btn-link cancel-link" disabled={portalBusy} onclick={onManageBilling}>{t.billing.cancelSubscription}</button>
              {/if}
              {#if portalError}<p class="err">{portalError}</p>{/if}
            {:else}
              <button class="btn btn-ghost" onclick={() => (showPricing = !showPricing)}>{t.billing.upgrade}</button>
              {#if showPricing}
                <div class="pricing-inline"><Pricing /></div>
              {/if}
            {/if}
          </div>

          {#if !session().user!.hasPassword}
            {#if proofSent}<p class="hint" role="status">{t.account.firstPasswordProofSent}</p>{/if}
            {#if pwError}<p class="err">{pwError}</p>{/if}
            <button class="btn btn-ghost" disabled={proofBusy} onclick={requestPasswordProof}>
              {t.account.setPassword}
            </button>
          {:else if pwOpen}
            <form class="pwform" onsubmit={(e) => { e.preventDefault(); onChangePassword(); }}>
              <!-- Hidden username so password managers associate the new password with this account. -->
              <input class="sr-only" type="text" name="username" autocomplete="username"
                     value={session().user!.email} readonly tabindex="-1" aria-hidden="true" />
              {#if session().user!.hasPassword}
                <label class="field"><span>{t.account.currentPassword}</span>
                  <input type="password" name="current-password" autocomplete="current-password"
                         bind:value={curPw} use:focusOnMount /></label>
              {/if}
              <label class="field"><span>{t.account.newPassword}</span>
                <input type="password" name="new-password" autocomplete="new-password"
                       bind:value={newPw} /></label>
              <label class="field"><span>{t.account.confirmPassword}</span>
                <input type="password" name="confirm-password" autocomplete="new-password"
                       bind:value={confirmPw} /></label>
              <p class="hint">{t.account.pwSignsOutNote}</p>
              {#if pwError}<p class="err">{pwError}</p>{/if}
              <button type="submit" class="btn btn-primary" disabled={pwBusy}>
                {session().user!.hasPassword ? t.account.changePassword : t.account.setPassword}
              </button>
              <button type="button" class="btn-link" onclick={() => { pwOpen = false; pwError = ""; curPw = ""; newPw = ""; confirmPw = ""; }}>{t.close}</button>
            </form>
          {:else}
            {#if pwDone}<p class="hint">{t.account.pwChanged}</p>{/if}
            <button class="btn btn-ghost" onclick={() => { pwOpen = true; pwDone = false; }}>
              {session().user!.hasPassword ? t.account.changePassword : t.account.setPassword}
            </button>
          {/if}

          {#if (session().user!.linkedMethods?.length ?? 0) > 0}
            <div class="linked">
              <p class="hint">{t.account.linkedTitle}</p>
              {#each session().user!.linkedMethods! as m (m)}
                <div class="linked-row">
                  <span>{provLabel(m)}</span>
                  {#if m !== "password"}
                    <button type="button" class="btn-link" onclick={() => doUnlink(m)}>{t.account.unlink}</button>
                  {/if}
                </div>
              {/each}
              {#if unlinkErr}<p class="err">{unlinkErr}</p>{/if}
            </div>
          {/if}

          {#if !embedded}
            <button class="btn btn-ghost" onclick={() => { open = false; navigate("me"); }}>{t.account.personalCenter}</button>
            <button class="btn btn-ghost" onclick={onLogout}>{t.account.signOut}</button>
          {/if}
        </div>
      {:else if registeredEmail}
        <div class="menu">
          <p class="hint">{t.account.verifySentBody(registeredEmail)}</p>
          <p class="hint">{t.account.checkSpamHint}</p>
          {#if resendAck}<p class="hint">{t.account.resendVerificationSent}</p>{/if}
          <button type="button" class="btn btn-ghost" disabled={resendDisabled} onclick={() => onResend(registeredEmail)}>
            {t.account.resendVerification}
          </button>
          <button type="button" class="btn-link"
                  onclick={() => { registeredEmail = ""; resendAck = false; resendDisabled = false; mode = "login"; }}>
            {t.account.toLogin}
          </button>
        </div>
      {:else if mode === "forgot"}
        <form class="menu" onsubmit={(e) => { e.preventDefault(); onForgot(); }}>
          {#if forgotSent}
            <p class="hint">{t.account.resetPasswordSent}</p>
            <p class="hint">{t.account.checkSpamHint}</p>
          {:else}
            <label class="field"><span>{t.account.email}</span>
              <input type="email" name="email" autocomplete="username"
                     bind:value={email} use:focusOnMount /></label>
            <button type="submit" class="btn btn-primary" disabled={forgotBusy}>{t.account.resetPasswordSend}</button>
          {/if}
          <button type="button" class="btn-link" onclick={() => { mode = "login"; forgotSent = false; error = ""; }}>
            {t.account.toLogin}
          </button>
        </form>
      {:else}
        <form class="menu" onsubmit={(e) => { e.preventDefault(); onSubmit(); }}>
          <label class="field"><span>{t.account.email}</span>
            <input type="email" name="email" autocomplete="username"
                   bind:value={email} use:focusOnMount /></label>
          <label class="field"><span>{t.account.password}</span>
            <input type="password" name="password"
                   autocomplete={mode === "register" ? "new-password" : "current-password"}
                   bind:value={password} /></label>
          {#if unverifiedEmail}
            <p class="hint">{t.account.unverifiedNotice}</p>
            <p class="hint">{t.account.checkSpamHint}</p>
            {#if resendAck}<p class="hint">{t.account.resendVerificationSent}</p>{/if}
            <button type="button" class="btn-link" disabled={resendDisabled} onclick={() => onResend(unverifiedEmail)}>
              {t.account.resendVerificationBtn}
            </button>
          {/if}
          {#if error}<p class="err">{error}</p>{/if}
          {#if pendingInDialog}
            <p class="hint" role="status" data-testid="signin-pending-deletion">{t.account.pendingDeletion}</p>
          {/if}
          {#if pendingInDialog && reactivateToken}
            {#if reactivateError}<p class="err">{reactivateError}</p>{/if}
            <button type="button" class="btn btn-primary" disabled={reactivateBusy} onclick={onReactivate}>
              {t.account.reactivate}
            </button>
          {:else}
            <button type="submit" class="btn btn-primary" disabled={submitting}>
              {mode === "register" ? t.account.createAccount : t.account.logInBtn}
            </button>
          {/if}
          <button type="button" class="btn-link" onclick={() => { mode = mode === "register" ? "login" : "register"; error = ""; unverifiedEmail = ""; pendingInDialog = false; }}>
            {mode === "register" ? t.account.toLogin : t.account.toRegister}
          </button>
          {#if mode === "login"}
            <button type="button" class="btn-link" onclick={() => { mode = "forgot"; error = ""; unverifiedEmail = ""; pendingInDialog = false; }}>
              {t.account.forgotPasswordLink}
            </button>
          {/if}

          {#if methods.google || methods.apple || methods.magic}
            <div class="sep">{t.account.or}</div>
          {/if}
          {#if methods.google}
            <a class="btn btn-ghost" href={googleLoginUrl()}>{t.account.continueGoogle}</a>
          {/if}
          {#if methods.apple}
            <a class="btn btn-ghost btn-apple" href={appleLoginUrl()}>{t.account.continueApple}</a>
          {/if}
          {#if methods.magic}
            {#if magicSent}
              <p class="hint">{t.account.linkSent}</p>
            {:else}
              <button type="button" class="btn btn-ghost" disabled={magicBusy} onclick={onSendLink}>{t.account.sendLink}</button>
            {/if}
          {/if}
        </form>
      {/if}
  {/snippet}
</div>

<style>
  .account { position: relative; font-size: var(--fs-xs); }
  .sign-in-card, .account-settings {
    box-sizing: border-box; background: var(--surface); border: 1px solid var(--border);
    border-radius: var(--radius); color: var(--text-h); font-size: var(--fs-sm);
  }
  .sign-in-card { max-width: 420px; margin: var(--space-5) auto; padding: clamp(16px, 4vw, 28px); }
  .sign-in-card h2 { font-size: var(--fs-h3); margin: 0 0 var(--space-2); }
  .sign-in-card > .hint { margin: 0 0 var(--space-4); }
  .identity { display: flex; gap: var(--space-2); align-items: center; justify-content: space-between; margin-bottom: var(--space-3); }
  .identity .address { overflow-wrap: anywhere; font-weight: 500; font-size: var(--fs-sm); color: var(--text-h); }
  .identity .btn { flex: none; }
  .account-settings { margin-bottom: var(--space-4); }
  .account-settings summary { cursor: pointer; padding: var(--space-3) var(--space-4); font-weight: 500; }
  .account-settings .menu { padding: 0 var(--space-4) var(--space-4); }
  .acct-btn {
    padding: var(--space-1) var(--space-3); border-radius: var(--radius-sm); border: 1px solid var(--border);
    background: var(--social-bg); color: var(--text-h); cursor: pointer; font: inherit; font-size: var(--fs-xs);
    max-width: 200px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
    transition: border-color .13s;
  }
  .acct-btn svg { display: block; margin: auto; }
  .acct-btn:hover { border-color: var(--accent-border); }
  .backdrop {
    position: fixed; inset: 0; z-index: 40; border: 0; padding: 0; cursor: default;
    background: rgba(0, 0, 0, .45); backdrop-filter: blur(1px);
  }
  .modal {
    position: fixed; z-index: 41; top: 50%; left: 50%; transform: translate(-50%, -50%);
    width: min(340px, calc(100vw - 32px)); max-height: calc(100vh - 32px); overflow: auto;
    padding: var(--space-5); border-radius: var(--radius); border: 1px solid var(--border);
    /* --surface, not --bg. This panel sits inside `.appshell.shell`, which
       re-points --surface at the reference's card — and custom properties
       inherit through the DOM whatever `position` says, so it gets the right
       one. `--bg` is NOT re-pointed, so the dialog painted #16171d over a
       #232326 pane while every card behind it was #2d2d30. Invisible in light,
       where --bg and --shell-card are both #ffffff, which is why measuring one
       theme missed it. */
    background: var(--surface); box-shadow: var(--shadow);
    text-align: start;
  }
  .close-x {
    position: absolute; top: 10px; inset-inline-end: 10px;
    display: grid; place-items: center;
    width: 28px; height: 28px; padding: 0; border-radius: var(--radius-sm); cursor: pointer;
    border: 1px solid transparent; background: none; color: var(--text); font-size: var(--fs-sm);
    transition: background .13s, color .13s;
  }
  .close-x:hover { background: var(--social-bg); color: var(--text-h); }
  .menu {
    display: flex; flex-direction: column; gap: var(--space-3);
  }
  /* The change-password <form> is semantic only (for password managers); it must
     not alter the flex-column layout of the surrounding .menu. */
  .pwform { display: contents; }
  /* Scoped under .menu to outrank the `.menu input` box styling. */
  .menu .sr-only {
    position: absolute; width: 1px; height: 1px; padding: 0; margin: -1px;
    overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; border: 0;
  }
  /* A persistent label, not a placeholder. app.css's `.ui-field` says it in as
     many words — "Placeholders may offer an example, but they are never the
     field's only name: they disappear as soon as the user types" — and this
     dialog was the one place in the product still doing it. The label text is
     the string that used to BE the placeholder, so nothing new is written and
     nothing needs translating; the placeholder is gone rather than repeated,
     because a label and an identical placeholder are the same word twice.
     Implicit association (the input inside its <label>) so no id has to be
     minted for a field that already knows its own name. */
  .menu .field { display: flex; flex-direction: column; gap: var(--space-1); text-align: start; }
  .menu .field > span { color: var(--text-h); font-size: var(--fs-sm); font-weight: 600; }
  .menu input {
    padding: var(--space-2) var(--space-3); border-radius: var(--radius-sm);
    /* --control-border, not --border: this is an interactive boundary and
       --border is 1.27:1 in light, far under WCAG 1.4.11's 3:1 floor. Same
       reasoning as `.btn` and `.ui-input` in app.css. */
    border: 1px solid var(--control-border);
    font: inherit; background: var(--control-bg); color: var(--text-h);
  }
  .menu .sep { text-align: center; color: var(--text); font-size: 12px; }
  /* Apple brand guidance: a solid black button, legible in both themes (fixed
     colors, not the theme's ghost-button background). */
  .btn-apple { background: #000; color: #fff; border-color: #000; }
  .menu .who { color: var(--text); }
  .linked { display: flex; flex-direction: column; gap: var(--space-1); padding-bottom: var(--space-3); border-bottom: 1px solid var(--border); }
  .linked-row { display: flex; align-items: center; justify-content: space-between; gap: var(--space-3); font-size: var(--fs-xs); color: var(--text-h); }
  .linked-row .btn-link { padding: 0; }
  .menu .hint { color: var(--text); font-size: var(--fs-xs); margin: 0; }
  /* Cancel sits on its own line under the billing buttons, small and underlined
     — discoverable but clearly secondary to Upgrade / Manage billing. */
  .billing-section .cancel-link { display: block; font-size: var(--fs-xs); margin-top: var(--space-1); }
  .menu .err { color: var(--danger); font-size: 12px; margin: 0; }

  .billing-section {
    display: flex; flex-direction: column; gap: var(--space-2);
    padding-bottom: var(--space-3); border-bottom: 1px solid var(--border);
  }
  .billing-section .plan-line { color: var(--text-h); }
  .billing-section .sub-status { color: var(--text); }
  .pricing-inline { margin-top: var(--space-2); }

  .billing-toast {
    position: fixed; z-index: 42; top: var(--space-3); left: 50%; transform: translateX(-50%);
    display: flex; align-items: center; gap: var(--space-3);
    padding: var(--space-2) var(--space-4); border-radius: var(--radius-sm); border: 1px solid var(--border);
    background: var(--surface); box-shadow: var(--shadow); color: var(--text-h); font-size: var(--fs-xs);
    max-width: calc(100vw - 32px);
  }
  .logout-notice { width: max-content; max-width: min(34rem, calc(100vw - 32px)); flex-wrap: wrap; line-height: 1.5; }
  .billing-toast.cancel { color: var(--text); }
  .reactivate-btn {
    padding: 2px var(--space-3); border: 1px solid var(--border); border-radius: var(--radius-sm);
    background: var(--accent-action); color: var(--accent-contrast, #fff); cursor: pointer; font-size: var(--fs-xs);
  }
  .reactivate-btn:disabled { opacity: 0.6; cursor: default; }
  .toast-close {
    display: inline-grid; place-items: center;
    padding: 0; border: 0; background: none; color: var(--text); cursor: pointer; font-size: var(--fs-xs);
  }
</style>
