// Shared negative product-copy rules for both /apps renderers.
//
// Keep ASCII alternatives inside word boundaries so fragments such as "fast"
// do not match unrelated words. CJK alternatives must stay outside `\b`: in
// JavaScript, `\b` is based on ASCII `\w`, so a boundary around Chinese text
// can never match.
//
// Every rule carries its own probes. They used to be a separate positional
// list in the SPA test, paired by index — which meant inserting or removing a
// rule silently re-paired the remaining ones with somebody else's probe. A rule
// and the evidence that it can fail belong in the same object.
export type ClaimRule = {
  why: string;
  re: RegExp;
  /** Phrasings the page IS allowed to use, removed before `re` is applied.
   *
   *  Remove permitted phrases before checking for unsupported channels. */
  allow?: RegExp;
  /** Strings this rule must match, in both maintained languages. A negative
   *  nobody has watched fire is a rule that protects nothing. */
  probes: string[];
  /** Strings this rule must NOT match — the true phrasings `allow` rescues,
   *  and the accurate DENIALS of the banned claim. Asserted wherever `probes`
   *  is. */
  permitted?: string[];
};

// ── denials are not claims ──────────────────────────────────────────────────
// Every rule here bans an assertion, and until 2026-08-28 each one fired on the
// banned words wherever they appeared — including in the sentence that told the
// truth. "No shipped client receives push notifications" was a violation of
// "no shipped client receives push"; "Relayium publishes no Windows app" was a
// violation of "ships no Windows app". That is backwards: the page is not only
// allowed to say those things, they are the correction, and a guard that
// punishes the fix pushes its editor into silence instead of accuracy.
//
// So a match inside a denial is not a violation. "Inside a denial" is judged
// per clause, and only from the negator FORWARD: a negator after the phrase
// ("available on Google Play, no really") does not unsay it, and one in a previous
// clause is a different statement.
const CLAUSE_SPLIT = /[.,;:!?—]|[。，；：！？]/g;
// Two halves, and they must stay two: the ASCII negators need `\b`, or "not"
// matches inside "notifications" and every push-notification sentence reads as
// its own denial. Per the note at the top of this file, `\b` around CJK can
// never match, so the Chinese negators are a separate, boundary-free
// alternation. Bare 无 and 不 are deliberately absent from it — they sit inside
// ordinary words (无需, 不再) — so only the compounds this copy uses are listed.
// `不在` joined them on 2026-09-08: "不在 Google Play 上架" is the Chinese for
// "Not on Google Play", and without it the page could not state that absence in
// Chinese at all — the store rule would fire on the very sentence that denies
// the claim, which is the exact failure this whole negator mechanism exists to
// prevent.
const NEGATOR_EN =
  /\b(?:no|not|never|neither|nor|without|none|cannot|can't|doesn't|don't|isn't|aren't|won't|lacks?|lacking)\b/i;
const NEGATOR_ZH =
  /没有|没|无法|不提供|不发布|不推出|不存在|不在|并非|并没|未发布|未上架|未推出|从不|绝不|尚无|均无/;

/** Is the match at `at` inside a clause whose negator precedes it? */
function insideDenial(text: string, at: number): boolean {
  let start = 0;
  for (const m of text.matchAll(CLAUSE_SPLIT)) {
    if (m.index >= at) break;
    start = m.index + m[0].length;
  }
  const before = text.slice(start, at);
  return NEGATOR_EN.test(before) || NEGATOR_ZH.test(before);
}

/** A claim string with the rule's permitted phrasings subtracted. */
export function claimSubject(text: string, rule: ClaimRule): string {
  return rule.allow ? text.replace(rule.allow, " ") : text;
}

/** Does this rule fire on this text? The one place `allow` is honoured, so no
 *  caller can check a rule and forget the exception. */
export function violatesClaim(text: string, rule: ClaimRule): boolean {
  const subject = claimSubject(text, rule);
  // `re` may carry /g from an earlier call site; exec from a known state.
  const re = new RegExp(rule.re.source, rule.re.flags.replace("g", "") + "g");
  for (let m = re.exec(subject); m; m = re.exec(subject))
    if (!insideDenial(subject, m.index)) return true;
  return false;
}

export const FORBIDDEN_APP_CLAIMS: ClaimRule[] = [
  {
    why: "a native app is not a faster transfer",
    re: /\b(?:faster|fastest|quicker|speed(?:ier)?|higher throughput)\b|更快|速度更快|更高的?速度/i,
    probes: ["faster transfers", "传输更快"],
    permitted: ["The app is not faster than the browser.", "原生应用并非更快。"],
  },
  {
    why: "there is no general native background transfer",
    re: /\b(?:in the background|background transfers?|background sync)\b|后台传输|后台同步|在后台/i,
    probes: ["background transfer", "支持后台传输"],
    permitted: ["There are no background transfers.", "没有后台传输。"],
  },
  {
    why: "no shipped client receives push",
    re: /\b(?:push notifications?|remote notifications?)\b|推送通知|推送/i,
    probes: ["push notifications", "支持推送通知"],
    permitted: ["No shipped client receives push notifications.", "任何已发布的客户端都没有推送通知。"],
  },
  {
    why: "only Apple distributes the apps through a store",
    re: /\b(?:testflight|play\s*store|google\s*play|microsoft\s*store)\b|谷歌商店|微软商店/i,
    probes: ["join the TestFlight", "on Google Play", "上架谷歌商店", "从微软商店下载"],
    permitted: [
      "Also on the Mac App Store.",
      "同时上架 Mac App Store。",
      // The accurate denials, in both maintained languages. The Android APK is
      // distributed from GitHub, so the page has to be able to say this.
      "Not on Google Play. It contains no Play Services.",
      "不在 Google Play 上架，不含 Play 服务。",
    ],
  },
  {
    why: "an in-development app is not promised for a date",
    re: /\b(?:coming soon|launching soon|available soon)\b|即将推出|即将上线|敬请期待/i,
    probes: ["coming soon", "即将推出"],
  },
  {
    why: "iPhone and iPad have a public app",
    re: /\b(?:no (?:public |native )?(?:iPhone|iOS|iPad)(?: or iPad)? app|iOS (?:development is paused|app is in development))\b|(?:iPhone|iPad|iOS).{0,12}(?:暂无公开客户端|没有原生应用|开发已暂停)|(?:不提供|没有发布) (?:iPhone|iOS)/i,
    probes: ["There is no public iPhone or iPad app.", "iPhone 和 iPad 暂无公开客户端。", "Relayium 不提供 iPhone 应用。"],
    permitted: ["Get the iOS app on the App Store.", "在 App Store 下载 iPhone 与 iPad 版。"],
  },
  {
    // Android stored-link uploads can continue with a foreground notification.
    // This does not provide an always-on receiver or background Inbox delivery.
    // Lookaround rather than a spanning match, for the same reason as before:
    // `insideDenial` judges the negator against the MATCH POSITION, so a
    // pattern starting at "Android" and running forward to "resident session"
    // would put the match before the "no" in "the Android app has no resident
    // session" — and the rule would reject the sentence that tells the truth.
    why: "Android receiving requires the open app and makes no physical-device certification claim",
    re: /(?<=\bAndroid\b[^.。]{0,40})(?:resident session|always[- ]on|background service|foreground service|receives? while closed|device[- ]certified)\b|(?:resident session|always[- ]on|background service|foreground service|receives? while closed|device[- ]certified)\b(?=[^.。]{0,40}\bAndroid\b)|(?<=Android[^。，；]{0,20})(?:常驻会话|始终在线|后台服务|前台服务|真机认证)|(?:常驻会话|始终在线|后台服务|前台服务|真机认证)(?=[^。，；]{0,20}Android)/i,
    probes: [
      "Android keeps a resident session",
      "the Android app is always-on",
      "Android runs a foreground service",
      "Android is device-certified",
      "Android 应用有常驻会话",
      "Android 始终在线",
      "Android 已通过真机认证",
    ],
    permitted: [
      // The accurate statements of the limit, which the page must be able to
      // make plainly in both maintained languages.
      "The Android app has no resident session and is not always-on.",
      "Android 应用没有常驻会话，也没有始终在线的接收端。",
      "Android has no foreground service, so leaving the app ends the transfer.",
      "Android 没有前台服务，离开应用就会结束传输。",
      // Naming the shipped 0.2.0 features is a fact, not an overclaim. These are
      // exactly the strings the old rule rejected.
      "On Android, Device Inbox receiving, nearby discovery, the share sheet and account sign-in all work while the app is open.",
      "在 Android 上，设备收件箱接收、附近设备发现、分享菜单与账户登录都在应用打开时可用。",
    ],
  },
];
