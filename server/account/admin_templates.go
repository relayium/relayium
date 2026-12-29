package account

import (
	"encoding/json"
	"fmt"
	"html/template"
	"strconv"
	"strings"
	"time"
)

type adminSettingsView struct {
	MaxFileSizeMB int64
	DailyQuotaMB  int64
	DefaultTTLHrs int64
	MaxTTLHrs     int64
	// DefaultRetention: 0=burn, 1=ttl, 2=count (see retentionBurn/TTL/Count).
	DefaultRetention       int64
	DefaultMaxDownloads    int64
	MaxMaxDownloads        int64
	StorageDiskCapMB       int64 // global logical storage ceiling (MiB); 0 = unlimited
	DisableCentralFallback bool  // when true, uploads never fall back to the app server's own disk
	NodeTrafficDefaultGB   int64 // default monthly relay traffic cap for official nodes (GB); 0 = unlimited
}

type adminHomeData struct {
	adminRouteData
	// Section is the route-owned page rendered by the shared template.
	Section string
	// Lang selects the console language for this request (admin_i18n.go).
	Lang       string
	Metrics    AdminMetrics
	Activation ActivationFunnelCounts
	// ActivationErr distinguishes an unavailable/failed aggregate read from a
	// real month whose three action counts are all zero.
	ActivationErr         bool
	ActivationOpenRatio   string
	ActivationOpenRatioOK bool
	ActivationPairRatio   string
	ActivationPairRatioOK bool
	Users                 []AdminUserRow
	Total                 int64
	Page                  int
	TotalPages            int
	Search                string
	Sort                  string
	Dir                   string
	Period                string            // 选定月 'YYYYMM'
	Months                []string          // 最近 12 个月（下拉，最新在前）
	PrevHref              string            // empty = no previous page
	NextHref              string            // empty = no next page
	SortHref              map[string]string // column key ("created"/"email"/"relayed"/"upload"/"download"/"storage") -> sort link on click
	Nodes                 []adminNodeView
	Plans                 []planView
	ActivePlans           []planView // subset of Plans with Active==true; used for the per-user plan dropdown
	// GrantablePlans is ActivePlans minus the free tier: exactly the set a
	// time-bounded membership grant may name. Filtered here rather than in the
	// template so the dropdown cannot offer a tier handleAdminGrantUserPlan would
	// then refuse — the same "the form cannot offer a value the write would
	// reject" rule the Apple product cycles follow.
	GrantablePlans []planView
	// Now is the render clock, in unix seconds. The users table needs it to tell
	// a grant that is still in force from one that has lapsed; that is a decision
	// about time, and a template func has no request clock to make it with.
	Now int64
	// GrantModeFromNow / GrantModeExtend / GrantMinDays / GrantMaxDays feed the
	// grant form its wire values and its numeric bounds FROM THE CONSTANTS the
	// parser enforces, rather than from literals typed into the template. Same
	// rule as AppleProductCycles and AppleProductKeyMaxLen below: a form that
	// offers a value the write would refuse is a control that silently stops
	// working, and a `max` attribute that disagrees with the server's ceiling is
	// worse than none — it invites an operator to type a number the console will
	// then reject.
	GrantModeFromNow string
	GrantModeExtend  string
	GrantMinDays     int64
	GrantMaxDays     int64
	// AppleProducts is the App Store product catalog, EVERY raw row in a stable
	// order — including the ones no purchase can currently resolve. The tier
	// dropdown on each row is fed from Plans (all tiers), not ActivePlans: a row
	// whose tier has been taken off sale must still render its own current
	// value, and retiring it is the operator's way out of that state.
	AppleProducts []appleProductView
	// AppleProductsErr means the catalog read FAILED. Same contract as ByoErr
	// and PasskeysErr: an empty catalog is a legitimate, common state, so
	// "could not read" must never render as "there are none".
	AppleProductsErr bool
	// AppleProductCycles is the cycle vocabulary for the row dropdowns, from the
	// same list the parser accepts, so the form cannot offer a value the write
	// would refuse.
	AppleProductCycles []string
	// AppleProductKeyMaxLen is the maxlength for the add form's key inputs, from
	// the same constant the parser and the store enforce (appleProductKeyMaxLen)
	// — same "the form cannot offer a value the write would refuse" rule as the
	// cycle dropdown. It is a hint, not the check: browsers count UTF-16 units
	// for maxlength while the bound is bytes, and nothing about a form field
	// binds a client anyway. The parser is the boundary.
	AppleProductKeyMaxLen int
	// ApplePurchaseGate is the global App Store new-purchase switch, rendered as
	// its own panel above the mapping table. It is deliberately NOT a column on
	// those rows: it changes nothing about any mapping, and an operator reaching
	// for it during an incident must not have to find it inside a table of
	// per-product edits.
	ApplePurchaseGate  applePurchaseGateView
	CollectionPolicies map[string]collectPolicy
	Settings           adminSettingsView
	// Passkeys are the registered admin credentials, listed so a never-used
	// entry (an attacker's planted credential) is visible. PasskeysErr marks a
	// failed read so the template can show an error instead of an empty table —
	// "could not read" must never be mistaken for "none registered".
	Passkeys    []AdminCredential
	PasskeysErr bool

	// ByoNodes are USER-CONTRIBUTED nodes, in their own table with their own
	// controls. It is ONE PAGE, filtered/ranked/paged in SQL (ListByoNodes),
	// never a second {{if}} pass over Nodes: the population is unbounded
	// (anyone can contribute a node, and the dashboard must not grow with the
	// user base), and the two tables must never be able to render each other's
	// rows — draining "our machine" and draining "a user's machine" are very
	// different acts. ByoNodeCount is the total number of MATCHES, not the
	// page length.
	ByoNodes     []adminNodeView
	ByoNodeCount int64
	// BYO table search + pagination state. ByoSearch is the filter (node id /
	// owner email / label / region) shared by both BYO sections; the pager
	// links carry it, and the user list's own q/sort/dir/page params, through
	// unchanged.
	ByoSearch     string
	ByoPage       int
	ByoTotalPages int
	ByoPrevHref   string // empty = no previous page
	ByoNextHref   string // empty = no next page
	ByoPages      []adminPageLink
	// ByoClearHref drops the BYO search while keeping the user list's own
	// params — "clear" must not double as "reset the rest of the page".
	ByoClearHref string
	// ByoErr means the BYO query FAILED. It must render as a failure, not as
	// an empty table: "共 0 台 / {{t $.Lang "没有匹配"}}的自带节点" in answer to a query that
	// errored is a confident wrong answer, and this is the table where acting
	// on "there is no such node" costs the most.
	ByoErr bool
	// ByoRemovedNodes is a SEPARATE, small section rendered below the main BYO
	// table for already-uninstalled BYO nodes, so /admin/nodes/{id}/restore —
	// the documented manual recovery for a mistaken deregistration — always has
	// a reachable row: the main table above lists only NON-removed nodes (see
	// SQLiteStore.ListByoNodes), so a removed node would never earn a row
	// there at all. It is searched with the same term as the main table AND
	// paged with its own param (brp), so a specific removed node stays findable
	// however old the uninstall is even when the search matches more of them
	// than fit in one short page.
	// ByoRemovedNodeCount is the total number of removed nodes MATCHING the
	// current search, not the page length.
	ByoRemovedNodes      []adminNodeView
	ByoRemovedNodeCount  int64
	ByoRemovedPage       int
	ByoRemovedTotalPages int
	ByoRemovedPrevHref   string
	ByoRemovedNextHref   string
	ByoRemovedPages      []adminPageLink
	ByoRemovedErr        bool // same contract as ByoErr, for the removed query
	// RetiredNodes (N-0930-7) lists retired nodes — deleted while something
	// still named them — newest first, capped at adminRetiredNodesShown, with
	// the queued deletes, upload sessions and objects GC is still working
	// through. Every other node list hides them (deleted_at = 0), so without
	// this an operator could not see why a deleted node's id lingers or that a
	// queue is stuck behind an unreachable machine. Read-only.
	RetiredNodes         []adminRetiredNodeView
	RetiredNodeCount     int64 // all retired rows, not just the ones shown
	RetiredQueuedDeletes int64 // queued deletes across the rows shown
	RetiredErr           bool  // the query failed: render a failure, not an empty table
	FleetTokens          []adminFleetTokenView
	FleetNodeCount       int    // count of Nodes with OwnerType == "fleet" (matches table body's guard)
	MintedToken          string // set once, right after minting; shown inline then gone
	MintedInstallCmd     string // install one-liner for the freshly minted token
	// CentralStoredBytes is the ciphertext currently held on the app server's own
	// disk (node_id unset) — the default fallback store, shown so the operator can
	// see how much rides on central and decide whether to disable it.
	CentralStoredBytes int64
	// RolloutFleet / RolloutByo are the two node-version rollout panels. They
	// are two SEPARATE fields, built by two separate reads, precisely so a
	// halted or unreadable byo track cannot take the fleet's controls with it —
	// see rolloutPanelView. Do not merge them into one field with a selector.
	RolloutFleet rolloutPanelView
	RolloutByo   rolloutPanelView
	// HaltedTracks is the top-of-page alert: one entry per track whose rollout
	// has STOPPED and is waiting on a human. The panels themselves sit at the
	// bottom of a long dashboard, and a halt that nobody scrolls to can sit
	// unnoticed for a day (the fleet ladder runs ~14h, a byo batch window 6h).
	// Empty on a healthy dashboard, and the template then renders nothing at
	// all — an "all clear" box people learn to ignore is not visibility.
	// Derived from the two panels, so it inherits their independence: an
	// unreadable track contributes nothing here and cannot suppress the other.
	HaltedTracks []rolloutHaltView
	// ReleaseNotice is the "a newer release exists" banner. Its zero value
	// renders nothing, which is also what a failed check produces — this
	// banner only ever makes a positive claim.
	ReleaseNotice releaseNoticeView
	// RolloutError is the banner shown when a rollout control was refused (bad
	// version, unknown track, the byo-behind-fleet gate, pausing a track that
	// is not rolling). Empty on a normal render.
	RolloutError string
	// Nonce is the per-request CSP script nonce, stamped on this page's inline
	// <script> tags so they run under a script-src without 'unsafe-inline'.
	Nonce string
}

type adminFleetTokenView struct {
	ID         string
	Name       string
	NodeID     string
	CreatedAt  int64
	LastUsedAt int64
}

type adminLoginData struct {
	adminRouteData
	// Lang selects the console language for this request (see admin_i18n.go).
	// It lives on the data rather than in the FuncMap because templates are
	// parsed once at package init and the language varies per request.
	Lang  string
	Error string
	// Passkey is true when at least one admin passkey is registered. Sign-in is
	// Passkey-only: with none registered the page explains how to enroll one
	// from the server instead of rendering a button that cannot succeed.
	Passkey bool
	Nonce   string // per-request CSP script nonce for the inline passkey script
}

// adminEnrollData is passed to adminEnrollTmpl. It carries no enrollment
// state: the grant lives only in the URL fragment the page's script reads.
type adminEnrollData struct {
	adminRouteData
	Lang  string
	Nonce string
}

// confirmPageData is passed to adminConfirmTmpl (RequireStepUp's confirmation
// page): the diff a pending high-risk write would apply, plus the token that
// identifies it so the confirm POST can retrieve (and burn) it.
type confirmPageData struct {
	adminRouteData
	// Lang selects the console language for this request (admin_i18n.go). It is
	// on the data, not in the FuncMap, because templates parse once at package
	// init while the language varies per request.
	Lang   string
	Token  string // pending-action token; echoed back as the confirm_token field
	Action string // audit action name (AuditSettings etc.), shown for context
	Target string // "-" for global actions, "plan:x" / "node:x" for scoped ones
	// Track / TrackLabel are set for the two ladder-changing rollout actions
	// only, and the page renders them as a banner above the diff. They exist
	// because those actions' blast radius is decided by the route ("fleet" = our
	// own machines, "byo" = every user's machine) rather than by any form field,
	// and a confirmation page that does not say which one is not a
	// confirmation. Empty for every other action.
	Track      string
	TrackLabel string
	// TrackNotice selects WHICH banner to render: "emergency" or "fast". A
	// discriminator, never the prose — the two actions give up materially
	// different things, so a shared parameterised sentence would be one edit
	// away from describing one while performing the other. Keeping both texts as
	// literals in the template also keeps them inside the console's translation
	// guard, which scans this file: copy that leaves admin_templates.go silently
	// leaves the English map behind with it. Set together with Track by
	// confirmBlastFor.
	TrackNotice string
	// Notice is a free-text warning banner about the TARGET rather than about
	// the submitted values — currently only the membership grant's
	// provider-coexistence summary (see confirmNoticeFor). It is prose composed
	// from live account state, so unlike TrackNotice it cannot be a discriminator
	// selecting a literal in this file. Rendered as TEXT, never as HTML: it is
	// built from provider names and counters, and the template must be the thing
	// that guarantees a stray character can never become markup. "" = no banner.
	Notice string
	// Changes is the field-level diff (diffFields' output) — the actual
	// anti-misclick mechanism: naming exactly what would change, not just
	// that "something" would.
	Changes []ChangeField
	// NeedFactor is false only inside the step-up grace window. It must
	// NEVER affect whether this page renders at all — only whether the
	// factor input below is required. See RequireStepUp's doc comment.
	NeedFactor bool
	Factor     string // StepUpPasskey, or StepUpNone when no passkey is registered (nothing can confirm)
	Nonce      string // per-request CSP script nonce for the inline passkey script
}

// passkeyB64JS is the base64url <-> ArrayBuffer pair WebAuthn needs on both the
// login page and the dashboard. Defined once here and pulled into each page's
// inline <script> with {{template "passkeyB64"}}, so the two never drift apart.
const passkeyB64JS = `{{define "passkeyB64"}}
  function dec(s){
    s = s.replace(/-/g,'+').replace(/_/g,'/');
    var pad = s.length % 4 ? '='.repeat(4 - s.length % 4) : '';
    var bin = atob(s + pad), out = new Uint8Array(bin.length);
    for (var i=0;i<bin.length;i++) out[i] = bin.charCodeAt(i);
    return out.buffer;
  }
  function enc(buf){
    var b = new Uint8Array(buf), s = '';
    for (var i=0;i<b.length;i++) s += String.fromCharCode(b[i]);
    return btoa(s).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');
  }
{{end}}`

// withPasskeyJS associates the shared passkeyB64 snippet with t. Both admin
// pages are parsed separately, so each has to be given its own association.
func withPasskeyJS(t *template.Template) *template.Template {
	return template.Must(t.Parse(passkeyB64JS))
}

// rolloutPanelTmpl renders ONE rollout track's panel (a rolloutPanelView) and
// is instantiated twice, once per track, from separate data.
//
// It is a template over a single track's view — it has no access to the other
// track and no way to name it — which is what keeps the two panels independent
// at the rendering layer too: every control below posts to
// /admin/rollout/{{.Track}}/..., so there is no shared form, no track selector,
// and no way for one track's state to disable the other's buttons. Keep it
// that way; collapsing the two panels into one form with a dropdown would
// recreate exactly the coupling the two-track design exists to avoid.
//
// The onsubmit="return confirm(...)" attributes below are DEAD CODE and must
// never be treated as a confirmation step: buildCSP emits
// script-src 'self' 'nonce-…' with no 'unsafe-inline' / 'unsafe-hashes', so the
// browser blocks inline event handlers and the form posts with no dialog. The
// only real 二次确认 is RequireStepUp's server-rendered confirmation page,
// which is why the emergency form (the one where it actually mattered) carries
// no onsubmit at all — it is behind step-up, and adminConfirmTmpl names the
// track in a banner.
//
// Node rows are capped at rolloutPanelMaxRows and ordered most-relevant-first
// (see rolloutNodeRows): the BYO track is every user's machine, so an
// uncapped one-row-per-node table is an unbounded page.
//
// The in-flight tag renders ONLY when fleetNodeStatus produced a label, with no
// fallback word. There used to be one — 更新中 — for a row that holds the slot
// with nothing being timed, which is precisely the state a HALTED track leaves
// behind (HaltRolloutTrack keeps current_node_id). Printing the very word this
// panel exists to remove, in the one case where the panel knows nothing is
// happening, is worse than printing nothing: the track-level line above already
// says 已中止 and gives the halt reason.
//
// The `never` class is driven by Status.Alarm, NOT by Status.Overdue. A crossed
// limit means opposite things in different bands — in the observing band it is
// the window succeeding — and colouring the successful case red is how an
// operator learns to ignore the colour. See rolloutNodeStatus.Alarm.
const rolloutPanelTmpl = `{{define "rolloutPanel"}}
<div class="ro-panel" id="rollout-{{.Track}}">
<h3>{{.Title}}（{{.Track}}）</h3>
{{if .Err}}
<p class="err">{{t $.Lang "读取该轨道状态失败，控制按钮已隐藏（另一条轨道不受影响）。"}}</p>
{{else}}
<p class="ro-state">{{t $.Lang "目标版本："}}<b>{{if .TargetVersion}}{{.TargetVersion}}{{else}}—{{end}}</b>{{t $.Lang "· 状态："}}<b>{{.StatusText}}</b>{{if .Emergency}} <span class="ro-emg">{{t $.Lang "紧急发布中（已跳过分批）"}}</span>{{end}}{{if .ManualFast}} <span class="ro-emg">{{t $.Lang "手动快速发布中（仍逐台，不设观察窗）"}}</span>{{end}}{{if .FastAfterCanary}} <span class="ro-emg">{{t $.Lang "安全快速发布中（首台保留完整观察窗，之后逐台不等待）"}}</span>{{end}} ·
{{t $.Lang "进度："}}{{.OnTarget}}/{{.Total}} {{t $.Lang "台已在目标版本"}} ·
{{if eq .Track "fleet"}}{{t $.Lang "正在更新："}}{{if .CurrentNodeID}}{{.CurrentNodeID}}{{else}}—{{end}}
{{else}}{{t $.Lang "当前批次："}}{{if .ByoBatch}}{{.ByoBatch}}%{{else}}{{t $.Lang "未开批"}}{{end}}{{end}}
{{if .StageStartedAt}} · {{t $.Lang "本阶段开始："}}{{ts .StageStartedAt}}{{end}}
</p>
{{if .NextStepText}}<div style="color:var(--muted);font-size:12px">{{.NextStepLabel}}：{{.NextStepText}}</div>{{end}}
{{if .RulesText}}<div style="color:var(--muted);font-size:12px">{{.RulesText}}</div>{{end}}
{{if .HaltedReason}}<p class="err">{{t $.Lang "中止原因："}}{{.HaltedReason}}</p>{{end}}

<div class="ro-ctl">
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/target" class="lim">
<input type="text" name="version" placeholder="v1.2.3" title="{{t $.Lang "目标版本（vMAJOR.MINOR.PATCH）"}}" style="width:110px">
<button type="submit">{{t $.Lang "设定目标版本"}}</button>
</form>
{{if eq .Status "rolling"}}
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/pause" class="lim"
  onsubmit="return confirm('{{t $.Lang "暂停该轨的发布？"}} {{.Track}}')"><button type="submit">{{t $.Lang "暂停"}}</button></form>
{{end}}
{{if eq .Status "halted"}}
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/resume" class="lim"
  onsubmit="return confirm('{{t $.Lang "继续该轨的发布？将从头重新分批。"}} {{.Track}}')"><button type="submit">{{t $.Lang "继续"}}</button></form>
{{end}}
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/rollback" class="lim"
  onsubmit="return confirm('{{t $.Lang "把该轨回滚到这个版本？"}} {{.Track}}')">
<input type="text" name="version" placeholder="v1.2.2" title="{{t $.Lang "回滚到的版本"}}" style="width:110px">
<button type="submit">{{t $.Lang "回滚"}}</button>
</form>
{{if .PreviousVersion}}
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/rollback-previous" class="lim"
  onsubmit="return confirm('{{t $.Lang "回滚到上一版本？"}} {{.PreviousVersion}}')">
<button type="submit" title="{{t $.Lang "回到该轨上一个目标版本；该版本当初已通过机队门槛，因此不受机队当前发布状态影响"}}">{{t $.Lang "回滚到上一版本（"}}{{.PreviousVersion}}）</button>
</form>
{{end}}
<form method="post" action="{{$.AdminPath}}/rollout/{{.Track}}/emergency" class="lim">
<input type="text" name="version" placeholder="v1.2.4" title="{{t $.Lang "紧急发布的版本"}}" style="width:110px">
<button type="submit" class="danger">{{t $.Lang "紧急发布"}}</button>
</form>
{{/* 手动快速发布：机队轨专有，且只在这条轨道已经结束时才给出。
     · action 里写死 fleet：路由只有 fleet 一条，渲染在 byo 面板上只会是个必然
       404 的按钮，更糟的是让人以为我们愿意批量推用户自己的机器。
     · 正在发布中 / 已暂停时不渲染：这个动作不能接管一轮在飞的发布，handler 和
       store 都会拒绝。按钮不在场从来不是守卫（handler 会重读全部条件），但一个
       唯一可能结果是被拒绝的按钮比没有按钮更糟。
     · from_status / from_version 把这次渲染看到的状态一起提交回去，handler 与
       store 都拿它比对：没有它，一个还停在「已完成 v1.0.0」的旧页面就能覆盖掉
       这期间新开的一轮发布。 */}}
{{if and (eq .Track "fleet") (or (not .Configured) (eq .Status "complete"))}}
{{/* 安全快速发布：先给这一个。两个按钮的可用条件完全一样（handler 与 store 也
     共用同一套守卫），差别只有一处——首台要不要保留 6 小时观察窗。把保留的那个
     放在前面，是因为"这个版本机队还没跑过"才是常态，而上面那个只有在某台机队
     节点已经完整观察过这个版本之后才成立。 */}}
<form method="post" action="{{$.AdminPath}}/rollout/fleet/fast-canary" class="lim">
<input type="hidden" name="from_status" value="{{.Status}}">
<input type="hidden" name="from_version" value="{{.TargetVersion}}">
<input type="text" name="version" placeholder="v1.2.4" title="{{t $.Lang "安全快速发布的版本"}}" style="width:110px">
<button type="submit" title="{{t $.Lang "立刻开始一轮机队发布：第一台完整保留 6 小时观察窗并且必须回报成功，之后的节点之间不再等待；仍一次一台，任一台没有回报成功即中止"}}">{{t $.Lang "安全快速发布（保留首台观察窗）"}}</button>
</form>
<form method="post" action="{{$.AdminPath}}/rollout/fleet/fast" class="lim">
<input type="hidden" name="from_status" value="{{.Status}}">
<input type="hidden" name="from_version" value="{{.TargetVersion}}">
<input type="text" name="version" placeholder="v1.2.4" title="{{t $.Lang "手动快速发布的版本"}}" style="width:110px">
<button type="submit" title="{{t $.Lang "立刻开始一轮机队发布：不设观察窗、节点之间不等待，但仍一次一台，任一台没有回报成功即中止。仅适用于机队已经完整观察过的版本"}}">{{t $.Lang "手动快速发布"}}</button>
</form>
{{end}}
</div>

<table>
<thead><tr><th>{{t $.Lang "节点"}}</th><th>{{t $.Lang "状态"}}</th><th>{{t $.Lang "当前版本"}}</th><th>{{t $.Lang "更新结果"}}</th><th>{{t $.Lang "从版本"}}</th><th>{{t $.Lang "下发时间(UTC)"}}</th></tr></thead>
<tbody>
{{range .Nodes}}
<tr>
<td>{{if .Label}}<b>{{.Label}}</b> {{end}}<span style="color:var(--muted);font-size:12px">{{.ID}}</span>
{{if .Status.Label}}<span class="ro-tag{{if .Status.Alarm}} never{{end}}">{{.Status.Label}}</span>{{end}}{{if .Status.Detail}}<div style="color:var(--muted);font-size:12px">{{.Status.Detail}}</div>{{end}}{{if .InBatch}}<span class="ro-tag">{{t $.Lang "本批次"}}</span>{{end}}{{if .PassedOverReason}}<div style="color:var(--muted);font-size:12px">{{.PassedOverReason}}</div>{{end}}</td>
<td>{{if .Online}}{{t $.Lang "在线"}}{{else}}{{t $.Lang "离线"}}{{end}}</td>
<td>{{if .Version}}{{.Version}}{{else}}—{{end}}{{if .OnTarget}} ✓{{end}}</td>
<td>{{if eq .Result "failed"}}<b class="never">{{.ResultText}}</b>{{else if eq .Result "rolled_back"}}<b class="never">{{.ResultText}}</b>{{else}}{{.ResultText}}{{end}}
{{/* 单台重试：三个条件都要成立 —— 机队轨、这台被越过、整条轨道已完成。
     只有机队轨有「被越过」这个概念（decideByo 的候选集不看 update_result），
     自带节点轨上这个按钮什么也做不到。handler 会重新读全部条件，按钮不在场
     不等于守卫在场。 */}}
{{if and (eq $.Track "fleet") .PassedOver (eq $.Status "complete")}}<form method="post" action="{{$.AdminPath}}/rollout/{{$.Track}}/retry" class="lim"
  onsubmit="return confirm('{{t $.Lang "重新下发？该轨道会回到发布中。"}} {{.ID}} → {{$.TargetVersion}}')">
<input type="hidden" name="node" value="{{.ID}}">
<button type="submit" title="{{t $.Lang "把这台重新放回发布队列；不改目标版本"}}">{{t $.Lang "重试"}}</button>
</form>{{end}}</td>
<td>{{if .UpdateFromVersion}}{{.UpdateFromVersion}}{{else}}—{{end}}</td>
<td>{{if .UpdateStartedAt}}{{ts .UpdateStartedAt}}{{else}}—{{end}}</td>
</tr>
{{else}}
<tr><td colspan="6" style="color:var(--muted)">{{t $.Lang "该轨道下暂无节点"}}</td></tr>
{{end}}
</tbody></table>
{{if .Hidden}}<p style="color:var(--muted);font-size:12px">{{t $.Lang "共"}} {{.Total}} {{t $.Lang "台，仅列出最需要关注的"}} {{len .Nodes}} {{t $.Lang "台（失败 / 发布中 / 落后版本优先），其余"}} {{.Hidden}} {{t $.Lang "台未显示。"}}</p>{{end}}
{{end}}
</div>
{{end}}`

// withRolloutPanel associates the per-track rollout panel template with t.
func withRolloutPanel(t *template.Template) *template.Template {
	return template.Must(t.Parse(rolloutPanelTmpl))
}

var adminLoginTmpl = template.Must(withPasskeyJS(template.New("login").Funcs(template.FuncMap{"t": adminT})).Parse(`<!doctype html>
<html><head><meta charset="utf-8"><title>Relayium Admin</title>
<style>:root{--a:#7c3aad;--bg:#faf9fb;--fg:#1a1420;--bd:#e5e4e7;--card:#fff;--muted:#6b6375}
@media(prefers-color-scheme:dark){:root{--a:#c084fc;--bg:#16171d;--fg:#f3f4f6;--bd:#2e303a;--card:#1c1d25;--muted:#9ca3af}}
*{box-sizing:border-box}
body{font:15px system-ui;max-width:360px;margin:80px auto;padding:0 16px;color:var(--fg);background:var(--bg)}
h1{font-size:20px;margin:0 0 16px}
form{background:var(--card);border:1px solid var(--bd);border-radius:12px;padding:20px}
input{font:inherit;padding:9px 11px;width:100%;margin:6px 0;border:1px solid var(--bd);border-radius:8px;background:var(--bg);color:var(--fg)}
button{font:inherit;font-weight:500;padding:10px 11px;width:100%;margin:10px 0 0;border:0;border-radius:8px;background:var(--a);color:#fff;cursor:pointer}
button:hover{filter:brightness(1.07)}
:focus-visible{outline:2px solid var(--a);outline-offset:2px}
.err{color:#e5484d;margin:0 0 10px}
.muted{color:var(--muted);margin:0 0 10px}
[hidden]{display:none!important}.langpick{display:inline-flex;gap:0;border:1px solid var(--bd);border-radius:7px;overflow:hidden}.langpick button{font:inherit;font-size:12px;padding:3px 8px;border:0;background:transparent;color:var(--muted);cursor:pointer;width:auto;margin:0}.langpick button.on{background:var(--a);color:#fff}</style></head>
<body><div style="display:flex;justify-content:space-between;align-items:center;margin:0 0 16px"><h1 style="margin:0">{{t $.Lang "Relayium 后台"}}</h1><form method="post" action="{{$.AdminPath}}/lang" class="langpick"><button type="submit" name="l" value="zh"{{if ne $.Lang "en"}} class="on" aria-current="true"{{end}}>中文</button><button type="submit" name="l" value="en"{{if eq $.Lang "en"}} class="on" aria-current="true"{{end}}>EN</button></form></div>
{{if .Error}}<p class="err">{{.Error}}</p>{{end}}
{{if .Passkey}}
<button type="button" id="passkey-login">{{t $.Lang "使用 passkey 登录"}}</button>
<p class="err" id="passkey-error" style="margin-top:10px" hidden></p>
<script nonce="{{.Nonce}}">
(function(){
  var btn = document.getElementById('passkey-login');
  var err = document.getElementById('passkey-error');
  // Passkey is the only way in, so a browser without WebAuthn gets a plain
  // explanation rather than a dead button.
  if (!window.PublicKeyCredential || !navigator.credentials) {
    btn.disabled = true;
    err.className = 'muted';
    err.textContent = '{{t $.Lang "这个浏览器不支持 passkey，请换一个支持 passkey 的浏览器或设备登录。"}}';
    err.hidden = false;
    return;
  }
{{template "passkeyB64"}}
  btn.addEventListener('click', function(){
    err.hidden = true; btn.disabled = true;
    fetch('{{$.AdminPath}}/passkey/login/begin', {method:'POST'})
      .then(function(r){
        if (r.ok) return r.json();
        // A non-JSON body (a proxy's 502 page) must not surface as a parser
        // error; fall back to the status so the operator can diagnose it.
        return r.json().then(function(j){ return j.error; }, function(){ return null; })
          .then(function(m){ throw new Error(m || '{{t $.Lang "服务器错误 "}}' + r.status); });
      })
      .then(function(o){
        var pk = o.publicKey;
        pk.challenge = dec(pk.challenge);
        if (pk.allowCredentials) pk.allowCredentials.forEach(function(c){ c.id = dec(c.id); });
        return navigator.credentials.get({publicKey: pk});
      })
      .then(function(c){
        return fetch('{{$.AdminPath}}/passkey/login/finish', {
          method:'POST', headers:{'Content-Type':'application/json'},
          body: JSON.stringify({
            id: c.id, rawId: enc(c.rawId), type: c.type,
            response: {
              clientDataJSON: enc(c.response.clientDataJSON),
              authenticatorData: enc(c.response.authenticatorData),
              signature: enc(c.response.signature),
              userHandle: c.response.userHandle ? enc(c.response.userHandle) : null
            }
          })
        });
      })
      .then(function(r){
        if (r.ok) { location.href = '{{$.AdminPath}}'; return; }
        return r.json().then(function(j){ return j.error; }, function(){ return null; })
          .then(function(m){ throw new Error(m || '{{t $.Lang "验证失败（服务器 "}}' + r.status + '）'); });
      })
      .catch(function(e){
        btn.disabled = false;
        if (e && e.name === 'NotAllowedError') {
          // WebAuthn fuses "user cancelled" and "no usable credential here"
          // into one NotAllowedError on purpose (it refuses to let a page
          // enumerate who is enrolled), and nothing on the client can split
          // them back apart. So say the one thing true of both, in muted text
          // rather than red: neither case is a failure the operator caused.
          err.className = 'muted';
          err.textContent = '{{t $.Lang "已取消，或这台设备上没有可用的 passkey。要添加这台设备，请在服务器上运行 relayium-server admin enroll start。"}}';
        } else {
          err.className = 'err';
          err.textContent = (e && e.message) || '{{t $.Lang "登录失败，请重试。"}}';
        }
        err.hidden = false;
      });
  });
})();
</script>
{{else}}
<p class="muted">{{t $.Lang "后台只能用 passkey 登录，目前还没有注册任何 passkey。"}}</p>
<p class="muted">{{t $.Lang "在服务器上以服务账户运行下面的命令，生成一次性注册链接；在浏览器里创建 passkey 后，回到终端核对指纹并批准。"}}</p>
<p class="muted"><code>relayium-server admin enroll start --name "MacBook"</code></p>
{{end}}
</body></html>`))

// adminConfirmTmpl draws RequireStepUp's confirmation page: the field-level
// diff a pending high-risk write would apply, plus a form that posts the
// pending-action token (and the passkey assertion) to
// /admin/confirm. Values interpolated below (Field/Old/New, Action, Target)
// include admin-supplied strings such as plan names, so this MUST stay
// html/template (auto-escaping), never text/template or raw string building.
var adminConfirmTmpl = template.Must(withPasskeyJS(template.New("confirm").Funcs(template.FuncMap{"t": adminT})).Parse(`<!doctype html>
<html><head><meta charset="utf-8"><title>{{t $.Lang "Relayium Admin · 确认操作"}}</title>
<style>:root{--a:#7c3aad;--bg:#faf9fb;--fg:#1a1420;--bd:#e5e4e7;--card:#fff;--muted:#6b6375;--soft:#f4f3ec}
@media(prefers-color-scheme:dark){:root{--a:#c084fc;--bg:#16171d;--fg:#f3f4f6;--bd:#2e303a;--card:#1c1d25;--muted:#9ca3af;--soft:#1f2028}}
*{box-sizing:border-box}
body{font:15px system-ui;max-width:520px;margin:60px auto;padding:0 16px;color:var(--fg);background:var(--bg)}
h1{font-size:20px;margin:0 0 6px}
.sub{color:var(--muted);font-size:13px;margin:0 0 18px}
.sub code{background:var(--soft);border-radius:4px;padding:1px 5px}
table{border-collapse:separate;border-spacing:0;width:100%;background:var(--card);border:1px solid var(--bd);border-radius:12px;overflow:hidden;margin:0 0 18px}
th,td{padding:8px 10px;text-align:left;border-bottom:1px solid var(--bd);font-size:13px}
th{background:var(--soft);font-weight:600}
tbody tr:last-child td{border-bottom:0}
td.old{color:var(--muted);text-decoration:line-through}
td.new{color:var(--a);font-weight:600}
form{background:var(--card);border:1px solid var(--bd);border-radius:12px;padding:20px}
input{font:inherit;padding:9px 11px;width:100%;margin:6px 0;border:1px solid var(--bd);border-radius:8px;background:var(--bg);color:var(--fg)}
button{font:inherit;font-weight:500;padding:10px 14px;border:0;border-radius:8px;background:var(--a);color:#fff;cursor:pointer}
button:hover{filter:brightness(1.07)}
:focus-visible{outline:2px solid var(--a);outline-offset:2px}
.actions{display:flex;gap:12px;align-items:center;margin-top:10px}
.actions a{color:var(--muted);text-decoration:none;font-size:13px}
.actions a:hover{text-decoration:underline}
.muted{color:var(--muted);font-size:13px;margin:0 0 10px}
.blast{border:2px solid #dc2626;border-radius:12px;padding:14px 16px;margin:0 0 18px;background:var(--card)}
.blast .t{color:#dc2626;font-weight:700;font-size:15px;margin:0 0 6px}
.blast .track{font-size:22px;font-weight:700;letter-spacing:.5px;margin:0 0 4px}
.blast .who{font-size:14px}.langpick{display:inline-flex;gap:0;border:1px solid var(--bd);border-radius:7px;overflow:hidden}.langpick button{font:inherit;font-size:12px;padding:3px 8px;border:0;background:transparent;color:var(--muted);cursor:pointer;width:auto;margin:0}.langpick button.on{background:var(--a);color:#fff}</style></head>
<body>
<h1>{{t $.Lang "请确认这项操作"}}</h1>
<p class="sub">{{t $.Lang "动作："}}<code>{{.Action}}</code>{{if ne .Target "-"}} · {{t $.Lang "目标："}}<code>{{.Target}}</code>{{end}}</p>

{{/* 两种「跳过阶梯」的确认横幅。两段文案分开写死、不做参数化：紧急发布放弃的是
     队列**和**失败闸门，手动快速发布放弃的只有等待。用一句可替换的话描述两者，
     迟早会有人照着其中一个的说明确认了另一个——而这一页的全部意义就是别让这
     种事发生。"仍然保证什么"那段只有快速发布有：紧急发布在这里没有可承诺的。
     两个分支都显式判断，没有兜底文案：将来多一个动作而漏了它的横幅，页面会
     少一段（看得见的缺口），而不是挂上另一个动作的说明（谎话）。 */}}
{{if .Track}}
<div class="blast">
{{if eq .TrackNotice "emergency"}}
<p class="t">{{t $.Lang "⚠ 紧急发布：跳过金丝雀与分批，整条轨道一次性放行"}}</p>
{{else if eq .TrackNotice "fast"}}
<p class="t">{{t $.Lang "⚠ 手动快速发布：跳过 canary 观察窗与节点之间的等待，立刻开始发布"}}</p>
{{else if eq .TrackNotice "fast-canary"}}
<p class="t">{{t $.Lang "安全快速发布：保留第一台的完整 canary 观察窗，只去掉其后节点之间的等待"}}</p>
{{end}}
<p class="track">{{t $.Lang "轨道："}}{{.Track}}</p>
<p class="who">{{.TrackLabel}}</p>
{{if eq .TrackNotice "fast"}}
<p class="who">{{t $.Lang "仍然逐台进行：一次只更新一台节点，每台都要自己校验签名、安装、重启并通过健康检查，并回报成功，队列才会继续下一台。只有「成功」才算过关：失败、回滚、跳过、拿不到产物或超时都会立刻中止本次发布，后面的节点不会被下发。"}}</p>
{{end}}
{{/* 安全快速发布自己的一段，同样写死、不与上面那段共用：两者唯一的区别就是首台
     那 6 小时，而这一段正是描述它的。共用一句参数化的话，等于把这一页仅有的
     判别点交给一个将来可能被改错的模板变量。 */}}
{{if eq .TrackNotice "fast-canary"}}
<p class="who">{{t $.Lang "第一台不加速：它保留完整的 6 小时观察窗，并且必须明确回报成功、运行的确实是目标版本，才算过关。只有首台过窗之后，后面的节点之间才不再等待。"}}</p>
<p class="who">{{t $.Lang "全程仍然逐台进行：一次只更新一台节点，每台都要自己校验签名、安装、重启并通过健康检查，并回报成功，队列才会继续下一台。失败、回滚、跳过、拿不到产物、掉心跳或超时都会立刻中止本次发布，后面的节点不会被下发。"}}</p>
{{end}}
</div>
{{end}}

{{/* 目标账号自身的风险横幅（目前只有限时会员授权用到）。它和上面的轨道横幅
     刻意分开：那一段说的是"这次操作会改动什么"，这一段说的恰恰相反 ——
     这里列出的支付渠道状态**不会**被这次授权改动，它照旧有效、照旧可能扣款。 */}}
{{if .Notice}}
<div class="blast">
<p class="t">{{t $.Lang "⚠ 该账号已存在支付渠道状态，本次授权不会改动它"}}</p>
<p class="who">{{.Notice}}</p>
</div>
{{end}}

{{if .Changes}}
<table>
<thead><tr><th>{{t $.Lang "字段"}}</th><th>{{t $.Lang "原值"}}</th><th>{{t $.Lang "新值"}}</th></tr></thead>
<tbody>
{{range .Changes}}<tr><td>{{.Field}}</td><td class="old">{{.Old}}</td><td class="new">{{.New}}</td></tr>{{end}}
</tbody>
</table>
{{else}}
<p class="muted">{{t $.Lang "该操作没有逐字段的差异可展示，请确认操作本身无误。"}}</p>
{{end}}

<form method="post" action="{{$.AdminPath}}/confirm" id="confirm-form">
<input type="hidden" name="confirm_token" value="{{.Token}}">
{{if .NeedFactor}}
{{if eq .Factor "passkey"}}
<input type="hidden" name="factor_assertion" id="factor-assertion">
<p class="muted">{{t $.Lang "用你注册的 passkey 确认这项操作。"}}</p>
<p class="muted" id="passkey-error" hidden></p>
{{else}}
<p class="muted">{{t $.Lang "没有已注册的 passkey，这项高危操作无法确认。请先在服务器上用 relayium-server admin enroll start 注册 passkey。"}}</p>
{{end}}
{{else}}
<p class="muted">{{t $.Lang "刚用 passkey 确认过，此次操作仍在 60 秒宽限期内，免再确认 —— 但请确认上面的改动无误。"}}</p>
{{end}}
<div class="actions">
{{if and .NeedFactor (eq .Factor "passkey")}}
<button type="button" id="passkey-confirm">{{t $.Lang "用 passkey 确认执行"}}</button>
{{else if not .NeedFactor}}
<button type="submit">{{t $.Lang "确认执行"}}</button>
{{end}}
<a href="{{$.AdminPath}}">{{t $.Lang "取消"}}</a>
</div>
</form>
{{if and .NeedFactor (eq .Factor "passkey")}}
<script nonce="{{.Nonce}}">
(function(){
  var btn = document.getElementById('passkey-confirm');
  var err = document.getElementById('passkey-error');
  var field = document.getElementById('factor-assertion');
  var form = document.getElementById('confirm-form');
  // Passkey is the only offered factor here, so a device with no WebAuthn
  // can't complete this action. Say so plainly instead of leaving a dead
  // button; the operator can retry from a device that has the passkey.
  if (!window.PublicKeyCredential || !navigator.credentials) {
    btn.disabled = true;
    err.textContent = '{{t $.Lang "这台设备不支持 passkey，请在注册了 passkey 的设备上确认。"}}';
    err.hidden = false;
    return;
  }
{{template "passkeyB64"}}
  btn.addEventListener('click', function(){
    err.hidden = true; btn.disabled = true;
    fetch('{{$.AdminPath}}/stepup/passkey/begin', {method:'POST'})
      .then(function(r){
        if (r.ok) return r.json();
        return r.json().then(function(j){ return j.error; }, function(){ return null; })
          .then(function(m){ throw new Error(m || '{{t $.Lang "服务器错误 "}}' + r.status); });
      })
      .then(function(o){
        var pk = o.publicKey;
        pk.challenge = dec(pk.challenge);
        if (pk.allowCredentials) pk.allowCredentials.forEach(function(c){ c.id = dec(c.id); });
        return navigator.credentials.get({publicKey: pk});
      })
      .then(function(c){
        // The assertion rides the confirm form as a hidden field (not a
        // separate fetch) so confirm_token and the factor are submitted
        // together to {{$.AdminPath}}/confirm in one request.
        field.value = JSON.stringify({
          id: c.id, rawId: enc(c.rawId), type: c.type,
          response: {
            clientDataJSON: enc(c.response.clientDataJSON),
            authenticatorData: enc(c.response.authenticatorData),
            signature: enc(c.response.signature),
            userHandle: c.response.userHandle ? enc(c.response.userHandle) : null
          }
        });
        form.submit();
      })
      .catch(function(e){
        btn.disabled = false;
        if (e && e.name === 'NotAllowedError') {
          err.textContent = '{{t $.Lang "已取消，或这台设备上没有可用的 passkey。"}}';
        } else {
          err.textContent = (e && e.message) || '{{t $.Lang "验证失败，请重试。"}}';
        }
        err.hidden = false;
      });
  });
})();
</script>
{{end}}
</body></html>`))

// adminEnrollTmpl is the one page a NEW admin passkey is created on. The
// enrollment grant arrives in the URL fragment (#...), which browsers never
// send to a server; the script below reads it, removes it from the address
// bar and history entry at once, and posts it only in request bodies. The
// page has no language picker on purpose: switching language reloads the
// page and would drop the fragment. Served no-store / no-referrer
// (handleAdminEnrollPage). What it produces is a PENDING credential: nothing
// here can sign in until the operator approves the shown fingerprint at the
// terminal.
var adminEnrollTmpl = template.Must(withPasskeyJS(template.New("enroll").Funcs(template.FuncMap{"t": adminT})).Parse(`<!doctype html>
<html><head><meta charset="utf-8"><meta name="referrer" content="no-referrer"><meta name="robots" content="noindex">
<title>{{t $.Lang "Relayium Admin · 添加 passkey"}}</title>
<style>:root{--a:#7c3aad;--bg:#faf9fb;--fg:#1a1420;--bd:#e5e4e7;--card:#fff;--muted:#6b6375;--soft:#f4f3ec}
@media(prefers-color-scheme:dark){:root{--a:#c084fc;--bg:#16171d;--fg:#f3f4f6;--bd:#2e303a;--card:#1c1d25;--muted:#9ca3af;--soft:#1f2028}}
*{box-sizing:border-box}
body{font:15px system-ui;max-width:520px;margin:60px auto;padding:0 16px;color:var(--fg);background:var(--bg)}
h1{font-size:20px;margin:0 0 12px}
.card{background:var(--card);border:1px solid var(--bd);border-radius:12px;padding:20px}
button{font:inherit;font-weight:500;padding:10px 14px;width:100%;border:0;border-radius:8px;background:var(--a);color:#fff;cursor:pointer}
button:disabled{opacity:.6;cursor:default}
:focus-visible{outline:2px solid var(--a);outline-offset:2px}
.muted{color:var(--muted);font-size:13px;margin:0 0 10px}
.err{color:#e5484d;margin:10px 0 0}
.fp{font:600 22px ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:1px;background:var(--soft);border-radius:8px;padding:12px;text-align:center;margin:10px 0}
code{background:var(--soft);border-radius:4px;padding:1px 5px;word-break:break-all}
[hidden]{display:none!important}</style></head>
<body>
<h1>{{t $.Lang "添加后台 passkey"}}</h1>
<div class="card">
<div id="enroll-start">
<p class="muted">{{t $.Lang "这个页面由服务器上的 relayium-server admin enroll start 命令生成的一次性链接打开。创建的 passkey 在你回到终端核对指纹并批准之前不能登录。"}}</p>
<button type="button" id="enroll-create">{{t $.Lang "在这台设备上创建 passkey"}}</button>
<p class="err" id="enroll-error" hidden></p>
</div>
<div id="enroll-done" hidden>
<p>{{t $.Lang "passkey 已创建，正在等待终端批准。请核对下面的指纹，然后在服务器上运行："}}</p>
<p class="fp" id="enroll-fp"></p>
<p class="muted"><code id="enroll-cmd"></code></p>
<p class="muted">{{t $.Lang "只有终端里显示的指纹与这里完全一致时才批准。批准前这枚 passkey 无法登录；链接过期后需要重新生成。"}}</p>
</div>
</div>
<script nonce="{{.Nonce}}">
(function(){
  // Take the grant out of the address bar and this history entry before
  // anything else runs, so it is not left behind for a screenshot, a shared
  // screen, or the back button.
  var grant = location.hash ? location.hash.slice(1) : '';
  try { history.replaceState(null, '', location.pathname); } catch (e) {}
  var btn = document.getElementById('enroll-create');
  var err = document.getElementById('enroll-error');
  function show(msg){ err.textContent = msg; err.hidden = false; }
  if (!grant) {
    btn.disabled = true;
    show('{{t $.Lang "链接不完整：请完整打开终端打印的注册链接（包括 # 之后的部分）。"}}');
    return;
  }
  if (!window.PublicKeyCredential || !navigator.credentials) {
    btn.disabled = true;
    show('{{t $.Lang "这个浏览器不支持 passkey，请换一个支持 passkey 的浏览器或设备。"}}');
    return;
  }
{{template "passkeyB64"}}
  function post(path, body){
    return fetch(path, {method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify(body)})
      .then(function(r){
        if (r.ok) return r.json();
        return r.json().then(function(j){ return j.error; }, function(){ return null; })
          .then(function(m){ throw new Error(m || '{{t $.Lang "服务器错误 "}}' + r.status); });
      });
  }
  btn.addEventListener('click', function(){
    err.hidden = true; btn.disabled = true;
    post('{{$.AdminPath}}/enroll/begin', {grant: grant})
      .then(function(o){
        var pk = o.publicKey;
        pk.challenge = dec(pk.challenge);
        pk.user.id = dec(pk.user.id);
        if (pk.excludeCredentials) pk.excludeCredentials.forEach(function(c){ c.id = dec(c.id); });
        return navigator.credentials.create({publicKey: pk});
      })
      .then(function(c){
        return post('{{$.AdminPath}}/enroll/finish', {grant: grant, credential: {
          id: c.id, rawId: enc(c.rawId), type: c.type,
          response: {
            clientDataJSON: enc(c.response.clientDataJSON),
            attestationObject: enc(c.response.attestationObject)
          }
        }});
      })
      .then(function(res){
        grant = '';
        document.getElementById('enroll-start').hidden = true;
        document.getElementById('enroll-fp').textContent = res.fingerprint;
        document.getElementById('enroll-cmd').textContent =
          'relayium-server admin enroll approve ' + res.enrollment + ' --fingerprint ' + res.fingerprint;
        document.getElementById('enroll-done').hidden = false;
      })
      .catch(function(e){
        btn.disabled = false;
        if (e && e.name === 'InvalidStateError') {
          show('{{t $.Lang "这台设备上已经有一枚后台 passkey，无需重复添加。"}}');
        } else if (e && e.name === 'NotAllowedError') {
          show('{{t $.Lang "已取消。可以再点一次重试。"}}');
        } else {
          show((e && e.message) || '{{t $.Lang "创建失败，请重试。"}}');
        }
      });
  });
})();
</script>
</body></html>`))

// Every onsubmit="return confirm(...)" in the template text below — on the
// node restore/remove/delete forms, the token revoke form, and the release
// notice's "发布 ... 到机队" button — is DEAD
// CODE, same as rolloutPanelTmpl's own onsubmit attributes (see the doc
// comment on that var): buildCSP emits script-src 'self' 'nonce-…' with no
// 'unsafe-inline' / 'unsafe-hashes', so the browser never runs an inline
// event handler and every one of these forms posts with no dialog. None of
// them must ever be read as "this control has a confirmation step".
//
// The release-rollout button is the newest and, on the page an admin visits
// most casually, the most consequential of the lot — it's why it gets its
// own guards instead of relying on the dead confirm(): handleAdminReleaseRollout
// re-evaluates releaseNotice — the very predicate the {{if .OfferButton}}
// below renders on — and refuses unless it still says OfferButton, AND
// refuses unless the posted version matches the server's own current
// GetReleaseCheck.LatestTag. With both of those in place the button can only
// ever set the target to the version the server itself currently reports as
// newest, and only in a state where this template would have drawn the button
// — so what remains is a misclick, not a stale-state hazard, and a step-up
// flow would just be answering a question those two guards already answer.
//
// Note the shape: the handler calls the predicate rather than restating it.
// Restating it is what let a stale page post while the panel showed nothing.
var adminUsersTmpl = template.Must(withRolloutPanel(withPasskeyJS(template.New("users").Funcs(template.FuncMap{
	"t":     adminT,
	"ts":    func(sec int64) string { return time.Unix(sec, 0).UTC().Format("2006-01-02 15:04") },
	"bytes": humanBytes,
	"pkfp":  AdminCredentialFingerprint,
	"gib":   func(b int64) int64 { return b / (1 << 30) },
	"period": func(p string) string {
		if t, err := time.Parse("200601", p); err == nil {
			return t.Format("2006-01")
		}
		return p
	},
}))).Parse(`<!doctype html>
<html><head><meta charset="utf-8"><title>Relayium Admin · {{if eq .Section "users"}}{{t $.Lang "用户"}}{{else if eq .Section "fleet"}}{{t $.Lang "机队"}}{{else}}{{t $.Lang "后台概览"}}{{end}}</title>
<style>:root{--a:#7c3aad;--bg:#faf9fb;--fg:#1a1420;--muted:#6b6375;--bd:#e5e4e7;--card:#fff;--soft:#f4f3ec}
@media(prefers-color-scheme:dark){:root{--a:#c084fc;--bg:#16171d;--fg:#f3f4f6;--muted:#9ca3af;--bd:#2e303a;--card:#1c1d25;--soft:#1f2028}}
*{box-sizing:border-box}
body{font:14px system-ui;margin:0 auto;max-width:1080px;padding:24px;color:var(--fg);background:var(--bg)}
h1{font-size:20px;margin:0}h2{font-size:15px;margin:0}
.top{display:flex;justify-content:space-between;align-items:center;gap:12px;margin-bottom:20px}
button{font:inherit;font-weight:500;padding:8px 14px;border:0;border-radius:8px;background:var(--a);color:#fff;cursor:pointer}
button:hover{filter:brightness(1.07)}
:focus-visible{outline:2px solid var(--a);outline-offset:2px}
.cards{display:flex;flex-wrap:wrap;gap:12px;margin:0 0 28px}
.card{border:1px solid var(--bd);border-radius:12px;padding:14px 18px;min-width:150px;background:var(--card)}
.card .n{font-size:22px;font-weight:600;color:var(--a)}.card .l{color:var(--muted);font-size:12px;margin-top:4px}
.funnel{margin:0 0 28px}.funnel .top{margin-bottom:12px}.funnel-note{color:var(--muted);font-size:12px;max-width:820px;margin:8px 0}.funnel-ratios{font-size:13px;margin:10px 0}.funnel-ratios span{display:inline-block;margin-right:18px}
.settings{margin:0 0 28px}.settings h2{margin-bottom:12px}
.settings .grid{display:grid;grid-template-columns:repeat(2,1fr);gap:12px;max-width:520px}
.settings label{display:flex;flex-direction:column;font-size:13px;gap:4px;color:var(--muted)}
.settings input{font:inherit;padding:7px 9px;border:1px solid var(--bd);border-radius:8px;background:var(--card);color:var(--fg)}
.settings button{grid-column:1/-1;width:max-content}
.search{display:flex;gap:8px}
.search input[type=text]{font:inherit;padding:7px 9px;border:1px solid var(--bd);border-radius:8px;background:var(--card);color:var(--fg)}
table{border-collapse:separate;border-spacing:0;width:100%;background:var(--card);border:1px solid var(--bd);border-radius:12px;overflow:hidden}
th,td{padding:9px 12px;text-align:left;border-bottom:1px solid var(--bd)}
th{background:var(--soft);font-weight:600;font-size:13px}
tbody tr:last-child td{border-bottom:0}tbody tr:hover{background:var(--soft)}
th a{text-decoration:none;color:inherit}th a:hover{color:var(--a)}
.pager{display:flex;gap:16px;align-items:center;margin:18px 0}
.pager a{color:var(--a);text-decoration:none}.pager a:hover{text-decoration:underline}
.pager .off{color:var(--muted);opacity:.55}
.mint{display:flex;gap:8px;margin:12px 0}
.mint input{font:inherit;padding:7px 9px;border:1px solid var(--bd);border-radius:8px;background:var(--card);color:var(--fg)}
.minted{background:var(--soft);border:1px solid var(--bd);border-radius:10px;padding:12px 14px;margin:12px 0}
.minted pre{white-space:pre-wrap;word-break:break-all;background:var(--card);border:1px solid var(--bd);border-radius:8px;padding:8px}
.lim{display:flex;gap:6px;align-items:center}
.lim input{width:70px;font:inherit;padding:5px 7px;border:1px solid var(--bd);border-radius:6px;background:var(--card);color:var(--fg)}
.lim button,td .danger{padding:5px 10px;font-size:12px}
.plan-row{display:flex;gap:6px;align-items:center;flex-wrap:wrap}
.plan-row input,.plan-row button{font:inherit;padding:5px 7px;border:1px solid var(--bd);border-radius:6px;background:var(--card);color:var(--fg)}
.plan-row input[type=text]{width:110px}
.plan-row input[type=number]{width:70px}
.plan-row button{background:var(--a);color:#fff;border:0;cursor:pointer;font-size:12px}
.plan-row label{display:flex;align-items:center;gap:4px;font-size:12px;color:var(--muted)}
.plan-row select{font:inherit;padding:5px 7px;border:1px solid var(--bd);border-radius:6px;background:var(--card);color:var(--fg);font-size:12px}
/* 支付渠道授权提示。红字而不是灰字：它出现在"能不能给这个账号发限时会员"这个
   决定的正上方，而它要说的恰恰是"这里还有一条可能在扣款的通道"。 */
td .warn{color:#e5484d;font-size:12px;margin-top:4px;max-width:280px}
td .off{color:var(--muted);opacity:.7}
.danger{background:#e5484d}
/* App Store 商品目录。行内表单沿用 .plan-row 的排布；这里只加"状态"这一列的
   配色 —— 它是操作员真正据以行动的那一列，绿/灰/红三档必须一眼分得开：
   生效中、已停用（自己关的，正常），以及"看着没问题但收不了款"的两种坏状态。 */
.apple-products{margin:0 0 28px}.apple-products h2{margin-bottom:6px}
.apple-note{color:var(--muted);font-size:12px;margin:0 0 12px;max-width:760px}
.ap-live{color:#2e9e4f;font-weight:600}
.ap-retired{color:var(--muted)}
.ap-broken{color:#e5484d;font-weight:600}
.apple-products .plan-row select{font:inherit;padding:5px 7px;border:1px solid var(--bd);border-radius:6px;background:var(--card);color:var(--fg)}
.apple-products .plan-row input[type=text]{width:200px}
.apple-products .ap-add{margin-top:12px}
.apple-gate .ap-gate-state{margin:0 0 8px}
.passkeys{margin:0 0 28px}.passkeys h2{margin-bottom:12px}
.passkeys .muted{color:var(--muted);font-size:13px;margin:10px 0 0}
.never{color:#e5484d;font-weight:600}
.err{color:#e5484d;margin:10px 0 0}
/* 自带节点表：整块靠一条琥珀色左边框和一句告警抬头与官方节点表区分开。视觉上
   必须一眼分得清 —— 在错的那张表上点"标记已移除"，后果完全不是一回事。 */
.byo-nodes{border-left:3px solid #d97706;padding-left:14px;margin:28px 0}
.byo-nodes h2{margin-bottom:6px}
.byo-warn{color:var(--muted);font-size:12px;margin:0 0 12px;max-width:760px}
.byo-search{display:flex;gap:8px;align-items:center;margin:0 0 12px}
.byo-search input[type=search]{font:inherit;padding:7px 9px;border:1px solid var(--bd);border-radius:8px;background:var(--card);color:var(--fg)}
.byo-search a{color:var(--a);text-decoration:none;font-size:13px}.byo-search a:hover{text-decoration:underline}
.byo-nodes-removed{border-left:3px solid var(--muted);padding-left:14px;margin:16px 0 28px;opacity:.85}
.byo-nodes-removed h2{margin-bottom:6px}
.rollout{margin:0 0 28px}.rollout h2{margin-bottom:12px}
.ro-panel{border:1px solid var(--bd);border-radius:12px;padding:14px 16px;margin:12px 0;background:var(--card)}
.ro-panel h3{font-size:14px;margin:0 0 8px}
.ro-state{margin:0 0 10px;color:var(--muted);font-size:13px}
.ro-emg{color:#e5484d;font-weight:600}
.halts{margin:0 0 20px}
.halt{border:1px solid #e5484d;border-left-width:5px;border-radius:10px;padding:12px 14px;margin:0 0 10px;background:var(--card)}
.halt b{color:#e5484d}
.halt-why{margin:6px 0;color:var(--fg);font-size:13px;word-break:break-word}
.halt a{color:var(--a);text-decoration:none;font-size:13px}.halt a:hover{text-decoration:underline}
.ro-ctl{display:flex;gap:10px;flex-wrap:wrap;margin:0 0 12px}
.ro-tag{margin-left:6px;font-size:11px;padding:1px 6px;border-radius:6px;background:var(--soft);color:var(--muted)}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin:-8px 0 24px;padding:5px;border:1px solid var(--bd);border-radius:12px;background:var(--card)}
.tabs a{padding:7px 11px;border-radius:8px;color:var(--muted);text-decoration:none;font-weight:600;font-size:13px}
.tabs a:hover{color:var(--fg);background:var(--soft)}.tabs a[aria-current=page]{color:#fff;background:var(--a)}
/* [hidden] alone loses to .mint's display:flex, so state it outright. */
[hidden]{display:none!important}.langpick{display:inline-flex;gap:0;border:1px solid var(--bd);border-radius:7px;overflow:hidden}.langpick button{font:inherit;font-size:12px;padding:3px 8px;border:0;background:transparent;color:var(--muted);cursor:pointer;width:auto;margin:0}.langpick button.on{background:var(--a);color:#fff}</style></head>
<body>
<div class="top"><h1>{{if eq .Section "users"}}{{t $.Lang "用户"}}{{else if eq .Section "fleet"}}{{t $.Lang "机队"}}{{else}}{{t $.Lang "后台概览"}}{{end}}</h1>
<div style="display:flex;gap:12px;align-items:center">
<form method="post" action="{{$.AdminPath}}/lang" class="langpick"><button type="submit" name="l" value="zh"{{if ne $.Lang "en"}} class="on" aria-current="true"{{end}}>中文</button><button type="submit" name="l" value="en"{{if eq $.Lang "en"}} class="on" aria-current="true"{{end}}>EN</button></form>
<form method="post" action="{{$.AdminPath}}/logout"><button type="submit">{{t $.Lang "退出"}}</button></form>
</div></div>
<nav class="tabs" aria-label="Relayium Admin">
<a href="{{$.AdminPath}}"{{if eq .Section "overview"}} aria-current="page"{{end}}>{{t $.Lang "后台概览"}}</a>
<a href="{{$.AdminPath}}/users"{{if eq .Section "users"}} aria-current="page"{{end}}>{{t $.Lang "用户"}}</a>
<a href="{{$.AdminPath}}/fleet"{{if eq .Section "fleet"}} aria-current="page"{{end}}>{{t $.Lang "机队"}}</a>
<a href="{{$.AdminPath}}/version-policy">{{t $.Lang "版本策略"}}</a>
<a href="{{$.AdminPath}}/audit">{{t $.Lang "审计日志"}}</a>
</nav>

{{if eq .Section "fleet"}}
{{with .ReleaseNotice}}
{{if .Enabled}}
{{if .Show}}
<section class="halts">
<div class="halt">
<b>{{t $.Lang "有新版本："}}{{.LatestTag}}</b>{{if .TargetTag}} {{t $.Lang "· 当前目标"}} {{.TargetTag}}{{else}} {{t $.Lang "· 尚未配置发布目标"}}{{end}}
{{if .OfferButton}}
<form method="post" action="{{$.AdminPath}}/release/rollout" class="lim"
  onsubmit="return confirm('{{t $.Lang "把机队轨的目标版本设为该版本并开始发布？"}} {{.LatestTag}}')">
<input type="hidden" name="version" value="{{.LatestTag}}">
<button type="submit">{{t $.Lang "发布"}} {{.LatestTag}} {{t $.Lang "到机队"}}</button></form>
{{else}}
<div class="halt-why">{{t $.Lang "机队轨上有一次发布尚未结束（目标"}} {{.TargetTag}}{{t $.Lang "，正在发布或已暂停），此处不提供一键发布：那会中止它、清掉记录在案的发布位置并从头开始，已暂停的发布也就无法再原样继续。要改目标请到下方机队面板手动设定。"}}</div>
{{end}}
<form method="post" action="{{$.AdminPath}}/release/dismiss" class="lim">
<input type="hidden" name="version" value="{{.LatestTag}}">
<button type="submit">{{t $.Lang "忽略此版本"}}</button></form>
</div>
</section>
{{else if .DismissedTag}}
<div style="color:var(--muted);font-size:12px">{{t $.Lang "已忽略"}} {{.DismissedTag}} ·
<form method="post" action="{{$.AdminPath}}/release/dismiss" class="lim" style="display:inline">
<input type="hidden" name="version" value="">
<button type="submit">{{t $.Lang "撤销"}}</button></form></div>
{{end}}
{{if .CheckedAt}}<div style="color:var(--muted);font-size:12px">{{t $.Lang "上次成功检查："}}{{ts .CheckedAt}} UTC</div>
{{else}}<div style="color:var(--muted);font-size:12px">{{t $.Lang "尚未成功检查过"}}</div>{{end}}
{{end}}
{{end}}

{{if .HaltedTracks}}
<section class="halts">
{{range .HaltedTracks}}
<div class="halt">
<b>{{t $.Lang "发布已中止："}}{{.Title}}（{{.Track}}）</b> {{t $.Lang "· 目标版本"}} {{if .Version}}{{.Version}}{{else}}—{{end}}
<div class="halt-why">{{if .Reason}}{{.Reason}}{{else}}{{t $.Lang "未记录中止原因"}}{{end}}</div>
<a href="#{{.Anchor}}">{{t $.Lang "前往该轨面板处理 ↓"}}</a>
</div>
{{end}}
</section>
{{end}}
{{end}}

{{if eq .Section "overview"}}
<section class="cards">
<div class="card"><div class="n">{{.Metrics.TotalUsers}}</div><div class="l">{{t $.Lang "总用户数"}}</div></div>
<div class="card"><div class="n">{{.Metrics.ActiveStoredFiles}}</div><div class="l">{{t $.Lang "未过期暂存文件"}}</div></div>
<div class="card"><div class="n">{{bytes .Metrics.ActiveStoredBytes}}</div><div class="l">{{t $.Lang "占用存储(近似)"}}</div></div>
<div class="card"><div class="n">{{bytes .Metrics.UploadBytes}}</div><div class="l">{{t $.Lang "上传 ·"}} {{period .Period}}</div></div>
<div class="card"><div class="n">{{bytes .Metrics.DownloadBytes}}</div><div class="l">{{t $.Lang "下载 ·"}} {{period .Period}}</div></div>
<div class="card"><div class="n">{{bytes .Metrics.RelayBytes}}</div><div class="l">{{t $.Lang "中继 ·"}} {{period .Period}}</div></div>
<div class="card"><div class="n">{{bytes .CentralStoredBytes}}</div><div class="l">{{t $.Lang "中央本地存储"}}{{if .Settings.DisableCentralFallback}}{{t $.Lang "（已关闭兜底）"}}{{end}}</div></div>
</section>
<section class="funnel" aria-labelledby="activation-funnel-title">
<div class="top">
<h2 id="activation-funnel-title">{{if eq $.Lang "en"}}Cross-network activation actions{{else}}跨网络激活动作{{end}}</h2>
<form method="get" action="{{$.AdminPath}}" class="search">
<label>{{if eq $.Lang "en"}}UTC month{{else}}UTC 月份{{end}}
<select name="period" onchange="this.form.submit()">
{{$sel := .Period}}{{range .Months}}<option value="{{.}}"{{if eq . $sel}} selected{{end}}>{{period .}}</option>{{end}}
</select></label>
<noscript><button type="submit">{{if eq $.Lang "en"}}Switch{{else}}切换{{end}}</button></noscript>
</form>
</div>
{{if .ActivationErr}}
<p class="err">{{if eq $.Lang "en"}}Activation aggregates are unavailable; zero is not being assumed.{{else}}激活聚合暂不可用；页面没有把读取失败当作零。{{end}}</p>
{{else}}
<div class="cards">
<div class="card"><div class="n">{{.Activation.CodeMinted}}</div><div class="l">{{if eq $.Lang "en"}}Successful code mints · actions{{else}}成功铸码 · 动作数{{end}}</div></div>
<div class="card"><div class="n">{{.Activation.RoomOpened}}</div><div class="l">{{if eq $.Lang "en"}}First admitted sockets · actions{{else}}首次接纳连接 · 动作数{{end}}</div></div>
<div class="card"><div class="n">{{.Activation.RoomPaired}}</div><div class="l">{{if eq $.Lang "en"}}First two-peer transitions · actions{{else}}首次双端成对 · 动作数{{end}}</div></div>
</div>
<p class="funnel-ratios">
{{if .ActivationOpenRatioOK}}<span>{{if eq $.Lang "en"}}Opened actions / mint actions:{{else}}首次接纳动作 / 铸码动作：{{end}} {{.ActivationOpenRatio}}</span>{{end}}
{{if .ActivationPairRatioOK}}<span>{{if eq $.Lang "en"}}Paired actions / opened actions:{{else}}成对动作 / 首次接纳动作：{{end}} {{.ActivationPairRatio}}</span>{{end}}
</p>
<p class="funnel-note">{{if eq $.Lang "en"}}These are first-party, identifier-free, best-effort lower-bound monthly action totals—not unique users, a cohort, or an exact conversion rate. Ratios divide same-month raw action totals only, are not cohort conversion, and are shown only when their denominator is nonzero; milestones may cross a UTC month boundary. The database stores only UTC month, one of three fixed stages, and a nonnegative integer count—no account, user, IP, code, room, device, session, token, user agent, referrer, platform, locale, exact timestamp, or content metadata.{{else}}这些是第一方、无标识符、尽力写入的每月动作数下界，不是独立用户数、同期群或精确转化率。比率只用同月原始动作总数相除，不是同期群转化，并且仅在分母非零时显示；里程碑可能跨越 UTC 月份。数据库只保存 UTC 月份、三个固定阶段之一和非负整数计数，不保存账户、用户、IP、配对码、房间、设备、会话、令牌、用户代理、来源页、平台、语言、精确时间或内容元数据。{{end}}</p>
{{end}}
</section>
{{end}}

{{if eq .Section "fleet"}}
<section class="nodes">
<h2>{{t $.Lang "官方节点（"}}{{.FleetNodeCount}}{{if eq $.Lang "en"}}){{else}}）{{end}}</h2>

{{if .MintedToken}}
<div class="minted">
<p>{{t $.Lang "新节点 Token（仅显示一次，请立即复制）："}}</p>
<pre>{{.MintedToken}}</pre>
<p>{{t $.Lang "在官方服务器上执行以下命令安装并启动节点："}}</p>
<pre>{{.MintedInstallCmd}}</pre>
</div>
{{end}}

<form method="post" action="{{$.AdminPath}}/nodes/token" class="mint">
<input type="text" name="name" placeholder="{{t $.Lang "节点备注名（如 cn-shanghai-1）"}}">
<button type="submit">{{t $.Lang "生成节点 Token"}}</button>
</form>

<table>
<thead><tr><th>{{t $.Lang "备注 / ID"}}</th><th>IP</th><th>{{t $.Lang "区域"}}</th><th>{{t $.Lang "状态"}}</th><th>{{t $.Lang "中继(本月/累计) / 上限"}}</th><th>{{t $.Lang "存储 / 硬盘上限"}}</th><th>{{t $.Lang "盘 剩余/总量"}}</th><th>{{t $.Lang "可存储"}}</th><th>{{t $.Lang "排空"}}</th><th>{{t $.Lang "剩余文件 / 最早可安全卸载"}}</th><th>{{t $.Lang "版本"}}</th><th>{{t $.Lang "备注名 · 限额(GB)"}}</th><th></th></tr></thead>
<tbody>
{{range .Nodes}}{{if eq .OwnerType "fleet"}}
<tr>
<td>{{if .Label}}<b>{{.Label}}</b><br>{{end}}<span style="color:var(--muted);font-size:12px">{{.ID}}</span></td>
<td>{{if .Host}}{{.Host}}{{else}}—{{end}}</td>
<td>{{.Region}}</td>
<td>{{if .Removed}}<span class="err">{{t $.Lang "已卸载"}}</span>
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/restore" class="lim" onsubmit="return confirm('{{t $.Lang "恢复该节点？它会重新进入放置/ICE/直连下载。"}}')"><button type="submit" title="{{t $.Lang "清除已卸载标记，让节点重新上线（不影响它的文件与历史）"}}">{{t $.Lang "恢复"}}</button></form>
{{else}}{{if .Online}}{{t $.Lang "在线"}}{{else}}{{t $.Lang "离线"}}{{end}}
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/remove" class="lim" onsubmit="return confirm('{{t $.Lang "手动标记该节点已卸载？用于卸载脚本联系不到中央、来不及自动登记的情况；节点会退出放置/ICE/直连下载，文件与历史保留，可随时用「恢复」撤销。"}}')"><button type="submit" title="{{t $.Lang "卸载脚本未能联系中央时的人工补救：标记为已移除"}}">{{t $.Lang "标记已移除"}}</button></form>
{{end}}</td>
<td>{{bytes .MonthRelayedBytes}} / {{bytes .RelayedBytes}} / {{if .EffectiveTrafficLimitBytes}}{{bytes .EffectiveTrafficLimitBytes}}{{else}}∞{{end}}</td>
<td>{{if .StorageEnabled}}{{bytes .StoredBytes}}{{else}}—{{end}} / {{if .DiskLimitBytes}}{{bytes .DiskLimitBytes}}{{else}}∞{{end}}</td>
<td>{{if .StorageEnabled}}{{bytes .StorageFree}} / {{bytes .StorageTotal}}{{else}}—{{end}}</td>
<td>{{if .StorageEnabled}}{{bytes .StorableBytes}}{{else}}—{{end}}</td>
<td>
{{if .Draining}}<span class="err">{{t $.Lang "排空中"}}</span>{{else}}{{t $.Lang "正常"}}{{end}}
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/draining" class="lim">
<input type="hidden" name="on" value="{{if .Draining}}0{{else}}1{{end}}">
<button type="submit">{{if .Draining}}{{t $.Lang "取消排空"}}{{else}}{{t $.Lang "开始排空"}}{{end}}</button>
</form>
{{if .FileCountUnknown}}{{else if and .Draining (not .StoredFileCount)}}
<div style="color:var(--muted);font-size:12px">{{t $.Lang "可以卸载了，在该机器上执行（先下载到文件、确认非空再运行——不要直接"}} <code>curl | sudo sh</code>，{{t $.Lang "链接一旦暂时不可达，这种管道写法会让整条命令"}}"{{t $.Lang "看起来成功"}}"、{{t $.Lang "实际什么都没做）："}}<br><code>curl -fsSL https://relayium.com/uninstall-node.sh -o uninstall-node.sh && [ -s uninstall-node.sh ] && sudo sh uninstall-node.sh</code></div>
{{else if .Draining}}
<div style="color:var(--muted);font-size:12px">{{t $.Lang "等最后一个文件过期后，在该机器上执行"}} <code>uninstall-node.sh</code> {{t $.Lang "卸载"}}</div>
{{end}}
</td>
<td>{{if .FileCountUnknown}}{{t $.Lang "文件数未知，请勿卸载"}}{{else if .StoredFileCount}}{{.StoredFileCount}} {{t $.Lang "个 /"}} {{ts .SafeToUninstallAt}}{{else}}{{t $.Lang "0 个 · 可随时卸载"}}{{end}}</td>
<td>{{.Version}}</td>
<td>
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/label" class="lim">
<input type="text" name="label" value="{{.Label}}" placeholder="{{t $.Lang "备注名"}}" title="{{t $.Lang "节点备注名"}}" style="width:110px">
<button type="submit">{{t $.Lang "改名"}}</button>
</form>
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/limits" class="lim">
<input type="number" name="traffic_limit_gb" min="0" value="{{gib .TrafficLimitBytes}}" title="{{t $.Lang "流量上限 GB/月，0=用全局默认"}}">
<input type="number" name="disk_limit_gb" min="0" value="{{gib .DiskLimitBytes}}" title="{{t $.Lang "硬盘上限 GB，0=无限"}}">
<button type="submit">{{t $.Lang "保存"}}</button>
</form>
</td>
<td>{{if .DeleteBlockersUnknown}}<span class="err">{{t $.Lang "无法读取剩余记录数，暂不提供删除"}}</span>{{else if .DeleteBlockers}}<span style="color:var(--muted);font-size:12px">{{.DeleteBlockers}} {{t $.Lang "条记录待清理（含已过期未回收的文件与上传会话），归零后才能删除"}}</span>{{else}}<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/delete" onsubmit="return confirm('{{t $.Lang "删除该官方节点？"}}')"><button type="submit" class="danger">{{t $.Lang "删除"}}</button></form>{{end}}</td>
</tr>
{{end}}{{end}}
</tbody></table>

</section>

{{/* 自带节点表。与官方节点表**刻意长得不一样**（独立 section、byo-nodes 类、
     黄色左边框、抬头一句话说明），因为把用户的机器当成自己的机器去排空/移除，
     后果完全不同：那台机器上的文件是用户自己的，而且我们并不拥有那台机器。
     没有"删除"按钮 —— 删行是官方节点的退役操作，用户的节点由用户自己删。
     这张表只列未卸载的节点（ListByoNodes 的 removed_at=0 过滤；已卸载的在下面
     独立小节），所以这里不需要"已卸载"分支——一台已卸载的节点永远不会出现在
     这张表里，恢复入口在下面那个不受本表分页影响的小节。 */}}
<section class="nodes byo-nodes">
{{/* 标题在查询失败时绝不能报"共 0 台"——那是把一次错误说成了一个答案。 */}}
<h2>{{t $.Lang "自带节点（用户机器）"}}</h2>
<p class="sub">{{if .ByoErr}}{{t $.Lang "查询失败"}}{{else}}{{if .ByoSearch}}{{t $.Lang "匹配："}}"{{.ByoSearch}}" · {{end}}{{t $.Lang "共"}} {{.ByoNodeCount}} · {{t $.Lang "第"}} {{.ByoPage}}/{{.ByoTotalPages}}{{end}}</p>
<p class="byo-warn">{{t $.Lang "这些不是我们的机器，是用户贡献的。排空/标记已移除只影响"}}<b>{{t $.Lang "该用户自己的"}}</b>{{t $.Lang "放置池与直连下载，机器本身仍在用户手里运行；先看清"}}"{{t $.Lang "剩余文件"}}"{{t $.Lang "再动手，节点上的文件没有副本。"}}</p>
{{/* 搜索是 GET（安全方法，不带 CSRF token）。用户列表已经属于独立路由，机队
     表单不携带它的 q/sort/dir/period/page；换搜索词时两个 BYO 页码也都归 1。 */}}
<form method="get" action="{{$.AdminPath}}/fleet" class="byo-search">
<input type="search" name="bq" value="{{.ByoSearch}}" placeholder="{{t $.Lang "搜索：节点 ID / 用户邮箱 / 备注名 / 区域"}}" maxlength="200" style="width:300px">
<button type="submit">{{t $.Lang "搜索"}}</button>
{{if .ByoSearch}}<a href="{{.ByoClearHref}}">{{t $.Lang "清除"}}</a>{{end}}
</form>
{{if .ByoErr}}<p class="err">{{t $.Lang "自带节点查询失败，下表"}}<b>{{t $.Lang "不是"}}</b>"{{t $.Lang "没有匹配"}}"{{t $.Lang "的结果——是这次查询没跑成功。请查看服务端日志后重试；在确认之前不要据此认定某台节点不存在。"}}</p>{{end}}
<table>
<thead><tr><th>{{t $.Lang "备注 / ID"}}</th><th>{{t $.Lang "所属用户"}}</th><th>IP</th><th>{{t $.Lang "状态"}}</th><th>{{t $.Lang "版本"}}</th><th>{{t $.Lang "最后心跳(UTC)"}}</th><th>{{t $.Lang "排空"}}</th><th>{{t $.Lang "剩余文件 / 最早可安全卸载"}}</th></tr></thead>
<tbody>
{{range .ByoNodes}}
<tr>
<td>{{if .Label}}<b>{{.Label}}</b><br>{{end}}<span style="color:var(--muted);font-size:12px">{{.ID}}</span></td>
<td><span style="color:var(--muted);font-size:12px">{{if .OwnerEmail}}{{.OwnerEmail}}{{else}}{{.OwnerUserID}}{{end}}</span></td>
<td>{{if .Host}}{{.Host}}{{else}}—{{end}}</td>
<td>{{if .Online}}{{t $.Lang "在线"}}{{else}}{{t $.Lang "离线"}}{{end}}
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/remove" class="lim" onsubmit="return confirm('{{t $.Lang "标记该用户节点已卸载？它会退出该用户的放置池/ICE/直连下载，文件与历史保留，可随时用「恢复」撤销。"}}')"><button type="submit" title="{{t $.Lang "把这台用户节点移出服务（可恢复）"}}">{{t $.Lang "标记已移除"}}</button></form>
</td>
<td>{{if .Version}}{{.Version}}{{else}}—{{end}}</td>
<td>{{if .LastSeenAt}}{{ts .LastSeenAt}}{{else}}—{{end}}</td>
<td>
{{if .Draining}}<span class="err">{{t $.Lang "排空中"}}</span>{{else}}{{t $.Lang "正常"}}{{end}}
<form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/draining" class="lim">
<input type="hidden" name="on" value="{{if .Draining}}0{{else}}1{{end}}">
<button type="submit">{{if .Draining}}{{t $.Lang "取消排空"}}{{else}}{{t $.Lang "开始排空"}}{{end}}</button>
</form>
</td>
<td>{{if .FileCountUnknown}}{{t $.Lang "文件数未知，请勿卸载"}}{{else if .StoredFileCount}}{{.StoredFileCount}} {{t $.Lang "个 /"}} {{ts .SafeToUninstallAt}}{{else}}{{t $.Lang "0 个 · 可随时移除"}}{{end}}</td>
</tr>
{{else}}
<tr><td colspan="8" style="color:var(--muted)">{{if .ByoErr}}{{t $.Lang "查询失败，结果未知"}}{{else if .ByoSearch}}{{t $.Lang "没有匹配的自带节点"}}{{else}}{{t $.Lang "暂无用户自带节点"}}{{end}}</td></tr>
{{end}}
</tbody></table>
{{/* 分页导航是 GET 链接，不是表单：翻页不改任何状态。带页码的链接（不只是
     上一页/下一页）是为了让"跳回第 1 页"这种最常见的动作只要一次点击。 */}}
{{if gt .ByoTotalPages 1}}
<div class="pager">
{{if .ByoPrevHref}}<a href="{{.ByoPrevHref}}">{{t $.Lang "← 上一页"}}</a>{{else}}<span class="off">{{t $.Lang "← 上一页"}}</span>{{end}}
{{range .ByoPages}}{{if .Current}}<b>{{.Num}}</b>{{else}}<a href="{{.Href}}">{{.Num}}</a>{{end}}{{end}}
{{if .ByoNextHref}}<a href="{{.ByoNextHref}}">{{t $.Lang "下一页 →"}}</a>{{else}}<span class="off">{{t $.Lang "下一页 →"}}</span>{{end}}
</div>
{{/* 见 adminByoNodesShown 的注释：排序键 last_seen_at 每次在线节点心跳
     （~30 秒一次）都会变，OFFSET 分页对仍在心跳的节点不是一次能走完的清点——
     翻页时可能跳过或重复看到同一台在线节点。只对搜索、以及不再心跳的节点
     （已离线/已卸载）才是可靠的。这里明说，免得管理员把"翻完所有页"当成
     "点清了所有在线节点"。 */}}
<p class="byo-warn">{{t $.Lang "翻页看到的是当前这一刻的快照：在线节点每次心跳都会重新排名，翻页不保证遍历到每一台在线节点（可能跳过或重复）。要确认某一台节点还在，请用上面的搜索定位，不要靠翻页去清点。"}}</p>
{{end}}
</section>

{{/* 已卸载的自带节点：独立成节、单独一套很短的分页（adminByoRemovedShown，远小
     于上面那张表的页长），跟上面那张表用不同的样式（灰色左边框、略微淡化），
     操作员一眼就能看出这是"卸载记录 + 手动纠错"区，不会跟当前在线的机器混着
     看、误按到"恢复"。这是 {{$.AdminPath}}/nodes/{id}/restore 的唯一入口——上面那张表
     只列未卸载节点，已卸载节点在那张表里永远不会出现。它也分页（brp）：搜索命
     中 6 台时，第 6 台不能够不着。只在有行或查询出错时渲染，免得健康的部署也要
     看一个空表。 */}}
{{if or .ByoRemovedNodes .ByoRemovedErr}}
<section class="nodes byo-nodes-removed">
{{/* 标题必须说清"当前有没有在过滤"。上面那张表带搜索时会写"匹配 X 的共 N 台"，
     这里以前只写一个光秃秃的"共 N 台"，看起来像是全部已卸载节点的总数，其实是
     过滤后的数量——同一页上两个口径不一致最容易读错。 */}}
<h2>{{t $.Lang "已卸载的自带节点"}}</h2>
<p class="sub">{{if .ByoRemovedErr}}{{t $.Lang "查询失败"}}{{else}}{{if .ByoSearch}}{{t $.Lang "匹配："}}"{{.ByoSearch}}" · {{end}}{{t $.Lang "共"}} {{.ByoRemovedNodeCount}} · {{t $.Lang "第"}} {{.ByoRemovedPage}}/{{.ByoRemovedTotalPages}}{{end}}</p>
{{if .ByoRemovedErr}}<p class="err">{{t $.Lang "已卸载自带节点查询失败，下面"}}<b>{{t $.Lang "不是"}}</b>"{{t $.Lang "没有匹配"}}"{{t $.Lang "的结果。请查看服务端日志后重试。"}}</p>{{end}}
<p class="byo-warn">{{t $.Lang "这些用户节点已被标记卸载，已退出对应用户的放置池/ICE/直连下载。如果是误操作或卸载脚本没跑完整，用「恢复」撤销——不影响它的文件与历史。"}}</p>
<table>
<thead><tr><th>{{t $.Lang "备注 / ID"}}</th><th>{{t $.Lang "所属用户"}}</th><th>IP</th><th>{{t $.Lang "版本"}}</th><th>{{t $.Lang "最后心跳(UTC)"}}</th><th></th></tr></thead>
<tbody>
{{range .ByoRemovedNodes}}
<tr>
<td>{{if .Label}}<b>{{.Label}}</b><br>{{end}}<span style="color:var(--muted);font-size:12px">{{.ID}}</span></td>
<td><span style="color:var(--muted);font-size:12px">{{if .OwnerEmail}}{{.OwnerEmail}}{{else}}{{.OwnerUserID}}{{end}}</span></td>
<td>{{if .Host}}{{.Host}}{{else}}—{{end}}</td>
<td>{{if .Version}}{{.Version}}{{else}}—{{end}}</td>
<td>{{if .LastSeenAt}}{{ts .LastSeenAt}}{{else}}—{{end}}</td>
<td><form method="post" action="{{$.AdminPath}}/nodes/{{.ID}}/restore" class="lim" onsubmit="return confirm('{{t $.Lang "恢复该用户节点？它会重新进入该用户的放置池/ICE/直连下载。"}}')"><button type="submit" title="{{t $.Lang "清除已卸载标记（不影响它的文件与历史）"}}">{{t $.Lang "恢复"}}</button></form></td>
</tr>
{{else}}
{{/* 与上面的实时节点表一致：查询出错时也要在表内给一行明确的"查询失败"，
     不能只留一个空 tbody——空表在这张"恢复"入口所在的表里尤其容易被读成
     "没有已卸载节点"。 */}}
<tr><td colspan="6" style="color:var(--muted)">{{if .ByoRemovedErr}}{{t $.Lang "查询失败，结果未知"}}{{else if .ByoSearch}}{{t $.Lang "没有匹配的已卸载节点"}}{{else}}{{t $.Lang "暂无已卸载节点"}}{{end}}</td></tr>
{{end}}
</tbody></table>
{{if gt .ByoRemovedTotalPages 1}}
<div class="pager">
{{if .ByoRemovedPrevHref}}<a href="{{.ByoRemovedPrevHref}}">{{t $.Lang "← 上一页"}}</a>{{else}}<span class="off">{{t $.Lang "← 上一页"}}</span>{{end}}
{{range .ByoRemovedPages}}{{if .Current}}<b>{{.Num}}</b>{{else}}<a href="{{.Href}}">{{.Num}}</a>{{end}}{{end}}
{{if .ByoRemovedNextHref}}<a href="{{.ByoRemovedNextHref}}">{{t $.Lang "下一页 →"}}</a>{{else}}<span class="off">{{t $.Lang "下一页 →"}}</span>{{end}}
</div>
{{end}}
</section>
{{end}}

{{/* N-0930-7：已删除但仍在清理的节点（retired）。其它节点列表都按 deleted_at = 0
     过滤，所以没有这张表时，操作员看不到被删节点为什么还占着 id、它的排队删除是不是
     卡在一台连不上的机器上。只读：这里没有任何操作，清理由 GC 完成后行会自动消失。
     只在有行或查询出错时渲染。 */}}
{{if or .RetiredNodes .RetiredErr}}
<section class="nodes retired-nodes">
<h2>{{t $.Lang "已删除、等待清理的节点"}}</h2>
<p class="sub">{{if .RetiredErr}}{{t $.Lang "查询失败"}}{{else}}{{t $.Lang "节点数："}}{{.RetiredNodeCount}} · {{t $.Lang "排队删除"}} {{.RetiredQueuedDeletes}}{{end}}</p>
<p class="byo-warn">{{t $.Lang "这些节点已被删除，不再参与放置、ICE、直连下载或滚动更新；保留它们只是为了让 GC 还能连到机器上删完残留的密文。下面的引用全部清零后，这一行会被自动移除。"}}</p>
<table>
<thead><tr><th>{{t $.Lang "备注 / ID"}}</th><th>{{t $.Lang "所属用户"}}</th><th>{{t $.Lang "删除时间(UTC)"}}</th><th>{{t $.Lang "排队删除"}}</th><th>{{t $.Lang "上传会话"}}</th><th>{{t $.Lang "文件记录"}}</th></tr></thead>
<tbody>
{{range .RetiredNodes}}
<tr>
<td>{{if .Label}}<b>{{.Label}}</b><br>{{end}}<span style="color:var(--muted);font-size:12px">{{.ID}}</span></td>
<td><span style="color:var(--muted);font-size:12px">{{if eq .OwnerType "fleet"}}{{t $.Lang "官方节点"}}{{else if .OwnerEmail}}{{.OwnerEmail}}{{else}}{{.OwnerUserID}}{{end}}</span></td>
<td>{{if .DeletedAt}}{{ts .DeletedAt}}{{else}}—{{end}}</td>
<td>{{.QueuedDeletes}}</td>
<td>{{.Sessions}}</td>
<td>{{.Files}}</td>
</tr>
{{else}}
<tr><td colspan="6" style="color:var(--muted)">{{t $.Lang "查询失败，结果未知"}}</td></tr>
{{end}}
</tbody></table>
</section>
{{end}}

<section class="nodes">
{{if .FleetTokens}}
<h2>{{t $.Lang "活跃节点 Token（"}}{{len .FleetTokens}}{{if eq $.Lang "en"}}){{else}}）{{end}}</h2>
<table>
<thead><tr><th>{{t $.Lang "备注名"}}</th><th>{{t $.Lang "创建时间(UTC)"}}</th><th>{{t $.Lang "最后使用"}}</th><th>{{t $.Lang "绑定节点"}}</th><th></th></tr></thead>
<tbody>
{{range .FleetTokens}}
<tr>
<td>{{.Name}}</td><td>{{ts .CreatedAt}}</td>
<td>{{if .LastUsedAt}}{{ts .LastUsedAt}}{{else}}—{{end}}</td>
<td>{{if .NodeID}}{{.NodeID}}{{else}}—{{end}}</td>
<td><form method="post" action="{{$.AdminPath}}/nodes/token/{{.ID}}/revoke" onsubmit="return confirm('{{t $.Lang "撤销该 Token？"}}')"><button type="submit" class="danger">{{t $.Lang "撤销"}}</button></form></td>
</tr>
{{end}}
</tbody></table>
{{end}}
</section>

<section class="rollout">
<h2>{{t $.Lang "节点版本发布"}}</h2>
{{if .RolloutError}}<p class="err">{{.RolloutError}}</p>{{end}}
{{template "rolloutPanel" .RolloutFleet}}
{{template "rolloutPanel" .RolloutByo}}
</section>
{{end}}

{{if eq .Section "users"}}
<section class="plans">
<h2>{{t $.Lang "套餐（"}}{{len .Plans}}{{if eq $.Lang "en"}}){{else}}）{{end}}</h2>
<table>
<thead><tr><th>ID</th><th>{{t $.Lang "名称"}}</th><th>{{t $.Lang "存储(MB)"}}</th><th>{{t $.Lang "流量(GB/月)"}}</th><th>{{t $.Lang "暂存天数"}}</th><th>{{t $.Lang "每日额度(MiB)"}}</th><th>{{t $.Lang "月付(分)"}}</th><th>{{t $.Lang "年付(分)"}}</th><th>{{t $.Lang "排序"}}</th><th>{{t $.Lang "启用"}}</th><th>{{t $.Lang "Stripe 月付价格ID"}}</th><th>{{t $.Lang "Stripe 年付价格ID"}}</th><th></th></tr></thead>
<tbody>
{{range .Plans}}
<tr><td colspan="13">
<form method="post" action="{{$.AdminPath}}/plans" class="plan-row">
<input type="hidden" name="id" value="{{.ID}}">
<span>{{.ID}}</span>
<input type="text" name="name" value="{{.Name}}" title="{{t $.Lang "名称"}}" required>
<input type="number" name="storage_mb" min="0" value="{{.StorageMB}}" title="{{t $.Lang "存储(MB)"}}">
<input type="number" name="traffic_gb" min="0" value="{{.TrafficGB}}" title="{{t $.Lang "流量(GB/月)"}}">
<input type="number" name="retention_days" min="0" value="{{.RetentionDays}}" title="{{t $.Lang "暂存天数"}}">
<input type="number" name="daily_quota_mb" min="0" value="{{.DailyQuotaMB}}" title="{{t $.Lang "每日额度(MiB)，0 = 用全局设置"}}">
<input type="number" name="price_monthly_cents" min="0" value="{{.PriceMonthlyCents}}" title="{{t $.Lang "月付(分)"}}">
<input type="number" name="price_yearly_cents" min="0" value="{{.PriceYearlyCents}}" title="{{t $.Lang "年付(分)"}}">
<input type="number" name="sort_order" min="0" value="{{.SortOrder}}" title="{{t $.Lang "排序"}}">
<label><input type="checkbox" name="active" value="1"{{if .Active}} checked{{end}}> {{t $.Lang "启用"}}</label>
<input type="text" name="stripe_price_monthly_id" value="{{.StripePriceMonthlyID}}" title="{{t $.Lang "Stripe 月付价格ID"}}" placeholder="price_...">
<input type="text" name="stripe_price_yearly_id" value="{{.StripePriceYearlyID}}" title="{{t $.Lang "Stripe 年付价格ID"}}" placeholder="price_...">
<button type="submit">{{t $.Lang "保存"}}</button>
</form>
</td></tr>
{{end}}
</tbody></table>
</section>

<section class="apple-products apple-gate">
<h2>{{t $.Lang "App Store 新购买总闸"}}</h2>
{{/* 这一节和下面的商品目录是两件事，所以是两个 section：目录决定「买了算哪个档」，
     总闸决定「现在还能不能买」。总闸关掉时，GET /api/billing/apple/catalog 一个商品
     都不返回——已经上架的旧版本客户端只能从服务器给的商品 ID 发起购买，于是它连购买
     都发不起来；新版本客户端还会读到 purchases.enabled=false，界面上说明是暂时的。

     它绝不影响已经付过钱的那一侧：交易上报、Transaction.updates、恢复购买、自动续订、
     App Store 服务端通知、以及已经生效的权益，一律照常。理由见 billing_apple_pause.go。*/}}
<p class="apple-note">{{t $.Lang "紧急停售开关：关掉之后，所有已发布的 App 版本都无法再发起新的 App Store 购买。它不改动任何商品映射，重新打开即恢复原样。它不会影响已经付过钱的交易上报、恢复购买、自动续订与已生效的权益。"}}</p>
{{if .ApplePurchaseGate.Err}}
<p class="err">{{t $.Lang "总闸状态读取失败，请查看服务端日志；读取恢复前不提供开关（这不等于「已暂停」）"}}</p>
{{else if .ApplePurchaseGate.Enabled}}
<p class="ap-gate-state"><span class="ap-live">{{t $.Lang "购买开放中"}}</span></p>
<form method="post" action="{{$.AdminPath}}/apple-purchases" class="plan-row">
<input type="hidden" name="enabled" value="0">
<button type="submit">{{t $.Lang "暂停新购买"}}</button>
</form>
{{else}}
<p class="ap-gate-state"><span class="ap-broken">{{t $.Lang "新购买已暂停"}}</span></p>
<form method="post" action="{{$.AdminPath}}/apple-purchases" class="plan-row">
<input type="hidden" name="enabled" value="1">
<button type="submit">{{t $.Lang "恢复新购买"}}</button>
</form>
{{end}}
</section>

<section class="apple-products">
<h2>{{t $.Lang "App Store 商品目录"}}{{if not .AppleProductsErr}}{{if eq $.Lang "en"}} ({{len .AppleProducts}}){{else}}（{{len .AppleProducts}}）{{end}}{{end}}</h2>
<p class="apple-note">{{t $.Lang "决定「哪个 App Store 商品对应哪个套餐」。这张表不会打开购买校验：校验器由服务器启动时的配置文件决定，没有配置时购买接口一律返回 503，这里写什么都一样。「生效中」只表示映射本身和套餐都在售。"}}</p>
{{/* 读取失败时，这一节除了那句错误提示什么都不渲染 —— 表格和"新增映射"表单
     都在 else 里。少渲染一张表是显而易见的；少渲染新增表单才是这里的重点：
     写入是 upsert，而"这个 key 是不是已经有行了"只有目录读得到。读失败时谁都
     无法回答这个问题，于是新增表单唯一能提供的操作就是盲写——把一条已存在的
     映射静默改指到别的档位上，而操作员看到的是空白页面，以为自己在新建。
     读失败 ⇒ 本节不提供任何写入入口，修好读再改。 */}}
{{if .AppleProductsErr}}
<p class="err">{{t $.Lang "商品目录读取失败，请查看服务端日志（这不等于「没有映射」）；读取恢复前不提供编辑入口"}}</p>
{{else}}
<table>
<thead><tr><th>{{t $.Lang "Bundle ID"}}</th><th>{{t $.Lang "商品 ID"}}</th><th>{{t $.Lang "套餐"}}</th><th>{{t $.Lang "周期"}}</th><th>{{t $.Lang "状态"}}</th><th>{{t $.Lang "更新时间(UTC)"}}</th></tr></thead>
<tbody>
{{range .AppleProducts}}
<tr>
<td>{{.BundleID}}</td><td>{{.ProductID}}</td>
<td>{{if .PlanName}}{{.PlanName}}{{else}}{{.PlanID}}{{end}}</td>
<td>{{.Cycle}}</td>
<td>
{{if eq .Status "live"}}<span class="ap-live">{{t $.Lang "生效中"}}</span>
{{else if eq .Status "retired"}}<span class="ap-retired">{{t $.Lang "已停用"}}</span>
{{else if eq .Status "plan_missing"}}<span class="ap-broken">{{t $.Lang "套餐不存在"}}</span>
{{else}}<span class="ap-broken">{{t $.Lang "套餐已下架，购买会被拒绝"}}</span>{{end}}
</td>
<td>{{if .UpdatedAt}}{{ts .UpdatedAt}}{{else}}—{{end}}</td>
</tr>
<tr><td colspan="6">
<form method="post" action="{{$.AdminPath}}/apple-products" class="plan-row">
<input type="hidden" name="bundle_id" value="{{.BundleID}}">
<input type="hidden" name="product_id" value="{{.ProductID}}">
<select name="plan_id" title="{{t $.Lang "套餐"}}">
{{/* 套餐不存在时先补一个"当前值"选项：否则下拉框里没有任何一项匹配这一行，
     浏览器会替操作员选中第一个套餐——于是"我只是想把这行停用"会顺手把它改指到
     另一个档位上。这一项必须排在最前且 selected。 */}}
{{if not .PlanFound}}<option value="{{.PlanID}}" selected>{{.PlanID}}{{t $.Lang "（不存在）"}}</option>{{end}}
{{$cur := .PlanID}}{{range $.Plans}}<option value="{{.ID}}"{{if eq .ID $cur}} selected{{end}}>{{.ID}}{{if not .Active}}{{t $.Lang "（已下架）"}}{{end}}</option>{{end}}
</select>
<select name="cycle" title="{{t $.Lang "周期"}}">
{{$cyc := .Cycle}}{{range $.AppleProductCycles}}<option value="{{.}}"{{if eq . $cyc}} selected{{end}}>{{.}}</option>{{end}}
</select>
<label><input type="checkbox" name="active" value="1"{{if .Active}} checked{{end}}> {{t $.Lang "启用"}}</label>
<button type="submit">{{t $.Lang "保存"}}</button>
</form>
</td></tr>
{{else}}
<tr><td colspan="6">{{t $.Lang "尚未配置任何 App Store 商品映射"}}</td></tr>
{{end}}
</tbody></table>

<form method="post" action="{{$.AdminPath}}/apple-products" class="plan-row ap-add">
<input type="text" name="bundle_id" placeholder="{{t $.Lang "Bundle ID"}}" maxlength="{{$.AppleProductKeyMaxLen}}" required>
<input type="text" name="product_id" placeholder="{{t $.Lang "商品 ID"}}" maxlength="{{$.AppleProductKeyMaxLen}}" required>
<select name="plan_id" title="{{t $.Lang "套餐"}}">
{{range .Plans}}<option value="{{.ID}}">{{.ID}}{{if not .Active}}{{t $.Lang "（已下架）"}}{{end}}</option>{{end}}
</select>
<select name="cycle" title="{{t $.Lang "周期"}}">
{{range .AppleProductCycles}}<option value="{{.}}">{{.}}</option>{{end}}
</select>
<label><input type="checkbox" name="active" value="1" checked> {{t $.Lang "启用"}}</label>
<button type="submit">{{t $.Lang "新增映射"}}</button>
</form>
{{end}}
</section>
{{end}}

{{if eq .Section "fleet"}}
<section class="settings" id="collection">
<h2>{{t $.Lang "文件收集"}}</h2>
<p>{{t $.Lang "固定地址按最近 24 小时计量。每日额外限制设为 0 表示不额外限制。"}}</p>
{{range $tier, $p := .CollectionPolicies}}
<details><summary>{{$tier}}</summary>
<form method="post" action="{{$.AdminPath}}/collections" class="grid">
<input type="hidden" name="tier" value="{{$tier}}">
<label>{{t $.Lang "允许接收"}}<input type="checkbox" name="enabled" value="1" {{if $p.Enabled}}checked{{end}}></label>
<label>{{t $.Lang "临时链接数"}}<input type="number" required min="1" name="links" value="{{$p.Links}}"></label>
<label>{{t $.Lang "每次文件数"}}<input type="number" required min="1" name="files" value="{{$p.Files}}"></label>
<label>{{t $.Lang "提交次数"}}<input type="number" required min="1" name="submissions" value="{{$p.Submissions}}"></label>
<label>{{t $.Lang "总字节数"}}<input type="number" required min="1" name="bytes" value="{{$p.Bytes}}"></label>
<label>{{t $.Lang "有效期（小时）"}}<input type="number" required min="1" name="hours" value="{{$p.Hours}}"></label>
<label>{{t $.Lang "每天创建数"}}<input type="number" required min="0" name="createsDay" value="{{$p.CreatesDay}}"></label>
<label>{{t $.Lang "每天提交数"}}<input type="number" required min="0" name="submissionsDay" value="{{$p.SubmissionsDay}}"></label>
<label>{{t $.Lang "每天字节数"}}<input type="number" required min="0" name="bytesDay" value="{{$p.BytesDay}}"></label>
<label>{{t $.Lang "并发提交数"}}<input type="number" required min="1" name="concurrent" value="{{$p.Concurrent}}"></label>
<button type="submit">{{t $.Lang "保存设置"}}</button>
</form></details>{{end}}
</section>
<section class="settings">
<h2>{{t $.Lang "暂存传输设置"}}</h2>
<form method="post" action="{{$.AdminPath}}/settings" class="grid">
<label>{{t $.Lang "单文件上限 (MiB)"}}<input type="number" name="max_file_size_mb" min="1" value="{{.Settings.MaxFileSizeMB}}"></label>
<label>{{t $.Lang "每账号每日额度 (MiB)"}}<input type="number" name="daily_quota_mb" min="1" value="{{.Settings.DailyQuotaMB}}"></label>
<label>{{t $.Lang "默认有效期 (小时)"}}<input type="number" name="default_ttl_hours" min="1" value="{{.Settings.DefaultTTLHrs}}"></label>
<label>{{t $.Lang "最长有效期 (小时)"}}<input type="number" name="max_ttl_hours" min="1" value="{{.Settings.MaxTTLHrs}}"></label>
<label>{{t $.Lang "默认保留策略"}}<select name="default_retention">
<option value="0"{{if eq .Settings.DefaultRetention 0}} selected{{end}}>{{t $.Lang "阅后即焚"}}</option>
<option value="1"{{if eq .Settings.DefaultRetention 1}} selected{{end}}>{{t $.Lang "保存N天"}}</option>
<option value="2"{{if eq .Settings.DefaultRetention 2}} selected{{end}}>{{t $.Lang "限定次数"}}</option>
</select></label>
<label>{{t $.Lang "默认下载次数上限"}}<input type="number" name="default_max_downloads" min="1" value="{{.Settings.DefaultMaxDownloads}}"></label>
<label>{{t $.Lang "下载次数上限的上限"}}<input type="number" name="max_max_downloads" min="1" value="{{.Settings.MaxMaxDownloads}}"></label>
<label>{{t $.Lang "全局存储上限 (MiB，0=无限)"}}<input type="number" name="storage_disk_cap_mb" min="0" value="{{.Settings.StorageDiskCapMB}}"></label>
<label>{{t $.Lang "节点默认流量上限 (GB/月，0=不限)"}}<input type="number" name="node_traffic_default_gb" min="0" value="{{.Settings.NodeTrafficDefaultGB}}"></label>
<label style="flex-direction:row;align-items:center;gap:8px;grid-column:1/-1"><input type="checkbox" name="disable_central_fallback" value="1" style="width:auto"{{if .Settings.DisableCentralFallback}} checked{{end}}>{{t $.Lang "关闭中央兜底：无可用存储节点时上传直接失败，不再落到本站服务器磁盘"}}</label>
<button type="submit">{{t $.Lang "保存设置"}}</button>
</form>
</section>
{{end}}

{{if eq .Section "overview"}}
<section class="passkeys">
<h2>{{t $.Lang "Passkey 登录"}}{{if not .PasskeysErr}}{{if eq $.Lang "en"}} ({{len .Passkeys}}){{else}}（{{len .Passkeys}}）{{end}}{{end}}</h2>
{{if .PasskeysErr}}
<p class="err">{{t $.Lang "凭据列表读取失败，请查看服务端日志"}}</p>
{{else}}
<table>
<thead><tr><th>{{t $.Lang "名称"}}</th><th>ID</th><th>{{t $.Lang "指纹"}}</th><th>{{t $.Lang "添加时间(UTC)"}}</th><th>{{t $.Lang "最后使用"}}</th></tr></thead>
<tbody>
{{range .Passkeys}}
<tr>
<td>{{.Name}}</td>
<td><code>{{.ID}}</code></td>
<td><code>{{pkfp .}}</code></td>
<td>{{ts .CreatedAt}}</td>
<td>{{if .LastUsedAt}}{{ts .LastUsedAt}}{{else}}<span class="never">{{t $.Lang "从未使用"}}</span>{{end}}</td>
</tr>
{{else}}
<tr><td colspan="5">{{t $.Lang "尚未添加 passkey"}}</td></tr>
{{end}}
</tbody></table>
{{end}}
<p class="muted">{{t $.Lang "这里只读。添加或撤销 passkey、强制登出所有会话，只能在服务器上用 relayium-server admin 命令完成——浏览器（包括已登录的会话）无法增删凭据。"}}</p>
<p class="muted"><code>relayium-server admin credentials list</code> · <code>relayium-server admin enroll start --name …</code> · <code>relayium-server admin credentials revoke &lt;ID&gt;</code> · <code>relayium-server admin sessions revoke-all</code></p>
</section>
{{end}}

{{if eq .Section "users"}}
<div class="top"><h2>{{t $.Lang "用量月份"}}</h2>
<form method="get" action="{{$.AdminPath}}/users" class="search">
<input type="hidden" name="q" value="{{.Search}}"><input type="hidden" name="sort" value="{{.Sort}}"><input type="hidden" name="dir" value="{{.Dir}}">
<select name="period" onchange="this.form.submit()">
{{$sel := .Period}}{{range .Months}}<option value="{{.}}"{{if eq . $sel}} selected{{end}}>{{period .}}</option>{{end}}
</select>
<noscript><button type="submit">{{t $.Lang "切换"}}</button></noscript>
</form></div>

<div class="top"><h2>{{t $.Lang "注册用户（"}}{{.Total}}{{if eq $.Lang "en"}}){{else}}）{{end}}</h2>
<form method="get" action="{{$.AdminPath}}/users" class="search">
<input type="text" name="q" value="{{.Search}}" placeholder="{{t $.Lang "搜索邮箱或显示名"}}">
<input type="hidden" name="sort" value="{{.Sort}}"><input type="hidden" name="dir" value="{{.Dir}}"><input type="hidden" name="period" value="{{.Period}}">
<button type="submit">{{t $.Lang "搜索"}}</button>
</form></div>

<table><thead><tr>
<th><a href="{{index .SortHref "email"}}">{{t $.Lang "邮箱"}}</a></th>
<th>{{t $.Lang "显示名"}}</th>
<th><a href="{{index .SortHref "created"}}">{{t $.Lang "注册时间(UTC)"}}</a></th>
<th>{{t $.Lang "登录方式"}}</th><th>{{t $.Lang "设备"}}</th>
<th><a href="{{index .SortHref "upload"}}">{{t $.Lang "上传"}}</a></th>
<th><a href="{{index .SortHref "download"}}">{{t $.Lang "下载"}}</a></th>
<th><a href="{{index .SortHref "relayed"}}">{{t $.Lang "中继"}}</a></th>
<th><a href="{{index .SortHref "storage"}}">{{t $.Lang "当前存储占用"}}</a></th>
<th>{{t $.Lang "套餐"}}</th>
<th>{{t $.Lang "订阅来源"}}</th>
<th>{{t $.Lang "限时会员授权"}}</th>
</tr></thead><tbody>
{{$plans := .ActivePlans}}
{{$grantable := .GrantablePlans}}
{{$now := .Now}}
{{range .Users}}<tr>
<td>{{.Email}}</td><td>{{.DisplayName}}</td><td>{{ts .CreatedAt}}</td>
<td>{{range $i, $m := .Methods}}{{if $i}}, {{end}}{{$m}}{{end}}</td>
<td>{{.DeviceCount}}</td>
<td>{{bytes .UploadBytes}}</td><td>{{bytes .DownloadBytes}}</td>
<td>{{bytes .RelayedBytes}}</td><td>{{bytes .StorageBytes}}</td>
<td>
<form method="post" action="{{$.AdminPath}}/users/plan" class="plan-row">
<input type="hidden" name="user_id" value="{{.ID}}">
<select name="plan_id">
{{$cur := .PlanID}}{{range $plans}}<option value="{{.ID}}"{{if eq .ID $cur}} selected{{end}}>{{.Name}}</option>{{end}}
</select>
<button type="submit">{{t $.Lang "分配"}}</button>
</form>
</td>
<td>{{if eq .PlanSource "admin"}}{{.PlanID}} · admin{{else if eq .PlanSource "stripe"}}{{.PlanID}} · stripe/{{.SubscriptionStatus}}{{else}}—{{end}}
{{/* An authority row says this account is BOUND to a payment channel. It does
     NOT say anything is currently billing — the account that produced the plan
     route's 409 projected free while holding an Apple authority and one
     dispatched attempt. So the badge names the authority and explicitly refuses
     to translate it into "subscribed"; the subscription state above is the only
     place that claim is ever made, and it comes from the projection. */}}
{{if .HasBillingAuthority}}<div class="warn">{{t $.Lang "⚠ 存在支付渠道授权："}}{{.BillingAuthorityProvider}}{{t $.Lang "（仅代表账号已绑定该渠道，不代表当前有生效订阅）"}}</div>{{end}}</td>
<td>
{{/* The time-bounded entitlement overlay. It is its own column, next to but
     never merged with the subscription source, because the two answer different
     questions: that one is "who is paying", this one is "what did an operator
     hand out, and until when". A grant whose instant has passed is shown as
     expired rather than hidden — an operator investigating why an account lost
     access needs to see that a comp ran out, not an empty cell. */}}
{{if .AdminGrantPlanID}}{{if gt .AdminGrantExpiresAt $now}}<div><strong>{{.AdminGrantPlanID}}</strong> · {{t $.Lang "到期"}} {{ts .AdminGrantExpiresAt}} UTC</div>{{else}}<div class="off">{{.AdminGrantPlanID}} · {{t $.Lang "已过期"}} {{ts .AdminGrantExpiresAt}} UTC</div>{{end}}{{else}}—{{end}}
<form method="post" action="{{$.AdminPath}}/users/grant" class="plan-row">
<input type="hidden" name="user_id" value="{{.ID}}">
<select name="plan_id" aria-label="{{t $.Lang "授权套餐"}}">
{{range $grantable}}<option value="{{.ID}}">{{.Name}}</option>{{end}}
</select>
<input type="number" name="grant_days" min="{{$.GrantMinDays}}" max="{{$.GrantMaxDays}}" step="1" value="30" required aria-label="{{t $.Lang "天数（1-1000）"}}">
<select name="grant_mode" aria-label="{{t $.Lang "授权方式"}}">
<option value="{{$.GrantModeFromNow}}">{{t $.Lang "从现在起（替换现有授权）"}}</option>
<option value="{{$.GrantModeExtend}}">{{t $.Lang "在现有未过期授权上顺延"}}</option>
</select>
<button type="submit">{{t $.Lang "授权"}}</button>
</form>
</td>
</tr>{{end}}
</tbody></table>

<div class="pager">
{{if .PrevHref}}<a href="{{.PrevHref}}">{{t $.Lang "← 上一页"}}</a>{{else}}<span class="off">{{t $.Lang "← 上一页"}}</span>{{end}}
<span>{{t $.Lang "第"}} {{.Page}} / {{.TotalPages}} {{t $.Lang "页"}}</span>
{{if .NextHref}}<a href="{{.NextHref}}">{{t $.Lang "下一页 →"}}</a>{{else}}<span class="off">{{t $.Lang "下一页 →"}}</span>{{end}}
</div>
{{end}}
</body></html>`))

// adminAuditRow is one audit_audit row, pre-formatted for display. Formatting
// (time, changes) happens in handleAdminAudit rather than via template funcs
// because renderAuditChanges needs to unmarshal Changes' JSON, which is
// awkward to express as a one-line template func and easier to unit-test as
// a plain Go function.
type adminAuditRow struct {
	Time    string
	Action  string
	Target  string
	Changes string // pre-rendered by renderAuditChanges; "—" when empty
	IP      string
	Auth    string
	StepUp  string
}

type adminAuditData struct {
	adminRouteData
	Lang     string // console language for this request (admin_i18n.go)
	Rows     []adminAuditRow
	Actions  []string // known action constants (audit.go's auditActions), for the filter dropdown
	Action   string   // currently selected filter; "" = all actions
	Page     int
	PrevHref string
	NextHref string
}

// adminAuditTmpl draws the read-only audit log page. Action/Target/Changes/IP
// all carry admin- or user-controlled strings (plan names, node labels, IP
// headers), so — same rule as adminConfirmTmpl above — this MUST stay
// html/template (auto-escaping), never text/template or raw string building.
var adminAuditTmpl = template.Must(template.New("audit").Funcs(template.FuncMap{"t": adminT}).Parse(`<!doctype html>
<html><head><meta charset="utf-8"><title>{{t $.Lang "Relayium Admin · 审计日志"}}</title>
<style>:root{--a:#7c3aad;--bg:#faf9fb;--fg:#1a1420;--bd:#e5e4e7;--card:#fff;--muted:#6b6375;--soft:#f4f3ec}
@media(prefers-color-scheme:dark){:root{--a:#c084fc;--bg:#16171d;--fg:#f3f4f6;--bd:#2e303a;--card:#1c1d25;--muted:#9ca3af;--soft:#1f2028}}
*{box-sizing:border-box}
body{font:14px system-ui;margin:0 auto;max-width:1080px;padding:24px;color:var(--fg);background:var(--bg)}
h1{font-size:20px;margin:0}
.top{display:flex;justify-content:space-between;align-items:center;gap:12px;margin-bottom:20px}
.top a{color:var(--a);text-decoration:none}.top a:hover{text-decoration:underline}
.filter{margin:0 0 16px}
.filter select{font:inherit;padding:7px 9px;border:1px solid var(--bd);border-radius:8px;background:var(--card);color:var(--fg)}
table{border-collapse:separate;border-spacing:0;width:100%;background:var(--card);border:1px solid var(--bd);border-radius:12px;overflow:hidden}
th,td{padding:9px 12px;text-align:left;border-bottom:1px solid var(--bd);font-size:13px}
th{background:var(--soft);font-weight:600}
tbody tr:last-child td{border-bottom:0}tbody tr:hover{background:var(--soft)}
.pager{display:flex;gap:16px;align-items:center;margin:18px 0}
.pager a{color:var(--a);text-decoration:none}.pager a:hover{text-decoration:underline}
.pager .off{color:var(--muted);opacity:.55}
:focus-visible{outline:2px solid var(--a);outline-offset:2px}.langpick{display:inline-flex;gap:0;border:1px solid var(--bd);border-radius:7px;overflow:hidden}.langpick button{font:inherit;font-size:12px;padding:3px 8px;border:0;background:transparent;color:var(--muted);cursor:pointer;width:auto;margin:0}.langpick button.on{background:var(--a);color:#fff}.tabs{display:flex;gap:12px;flex-wrap:wrap;margin:0 0 22px}.tabs a{color:var(--muted);text-decoration:none;font-weight:600}.tabs a[aria-current=page]{color:var(--a)}</style></head>
<body>
<div class="top"><h1>{{t $.Lang "审计日志"}}</h1><form method="post" action="{{$.AdminPath}}/lang" class="langpick"><button type="submit" name="l" value="zh"{{if ne $.Lang "en"}} class="on" aria-current="true"{{end}}>中文</button><button type="submit" name="l" value="en"{{if eq $.Lang "en"}} class="on" aria-current="true"{{end}}>EN</button></form></div>
<nav class="tabs" aria-label="Relayium Admin"><a href="{{$.AdminPath}}">{{t $.Lang "后台概览"}}</a><a href="{{$.AdminPath}}/users">{{t $.Lang "用户"}}</a><a href="{{$.AdminPath}}/fleet">{{t $.Lang "机队"}}</a><a href="{{$.AdminPath}}/version-policy">{{t $.Lang "版本策略"}}</a><a href="{{$.AdminPath}}/audit" aria-current="page">{{t $.Lang "审计日志"}}</a></nav>

<form method="get" action="{{$.AdminPath}}/audit" class="filter">
<select name="action" onchange="this.form.submit()">
<option value=""{{if eq .Action ""}} selected{{end}}>{{t $.Lang "全部动作"}}</option>
{{$sel := .Action}}{{range .Actions}}<option value="{{.}}"{{if eq . $sel}} selected{{end}}>{{.}}</option>{{end}}
</select>
<noscript><button type="submit">{{t $.Lang "筛选"}}</button></noscript>
</form>

<table>
<thead><tr><th>{{t $.Lang "时间(UTC)"}}</th><th>{{t $.Lang "动作"}}</th><th>{{t $.Lang "目标"}}</th><th>{{t $.Lang "变更"}}</th><th>IP</th><th>{{t $.Lang "登录方式"}}</th><th>{{t $.Lang "步进因子"}}</th></tr></thead>
<tbody>
{{range .Rows}}<tr>
<td>{{.Time}}</td>
<td>{{.Action}}</td>
<td>{{.Target}}</td>
<td>{{.Changes}}</td>
<td>{{.IP}}</td>
<td>{{.Auth}}</td>
<td>{{if .StepUp}}{{.StepUp}}{{else}}—{{end}}</td>
</tr>{{else}}
<tr><td colspan="7">{{t $.Lang "暂无记录"}}</td></tr>
{{end}}
</tbody></table>

<div class="pager">
{{if .PrevHref}}<a href="{{.PrevHref}}">{{t $.Lang "← 上一页"}}</a>{{else}}<span class="off">{{t $.Lang "← 上一页"}}</span>{{end}}
<span>{{t $.Lang "第"}} {{.Page}} {{t $.Lang "页"}}</span>
{{if .NextHref}}<a href="{{.NextHref}}">{{t $.Lang "下一页 →"}}</a>{{else}}<span class="off">{{t $.Lang "下一页 →"}}</span>{{end}}
</div>
</body></html>`))

// auditChangeRaw mirrors ChangeField's JSON shape for decoding a stored
// changes column back out. It's a separate type (rather than reusing
// ChangeField directly) only because that's clearer about which direction
// this file's code moves in — DB JSON in, display string out — though the
// wire shape is identical on purpose.
type auditChangeRaw struct {
	Field string `json:"field"`
	Old   any    `json:"old"`
	New   any    `json:"new"`
}

// renderAuditChanges turns a stored changes JSON array into a compact,
// one-line, human-readable string for the audit table's "变更" column.
// Values are storage-layer raw (bytes/seconds, see AuditEntry.Changes'
// doc comment) — this deliberately does NOT invent a bytes/duration
// formatter per field (there's no reliable way to know which fields are
// which unit from the JSON alone); "field: old → new" is enough to make
// the row legible, and the raw numbers are still there for anyone who
// needs the exact value.
//
// An empty array ("[]", encodeChanges' floor value) renders as "—", never
// the literal "[]" — a bare bracket pair reads as a rendering bug, not as
// "nothing changed".
func renderAuditChanges(lang, raw string) string {
	var fields []auditChangeRaw
	if err := json.Unmarshal([]byte(raw), &fields); err != nil || len(fields) == 0 {
		return "—"
	}
	parts := make([]string, 0, len(fields))
	for _, f := range fields {
		old := adminT(lang, "(新增)")
		if f.Old != nil {
			old = formatChangeValue(f.Old)
		}
		parts = append(parts, fmt.Sprintf("%s: %s → %s", f.Field, old, formatChangeValue(f.New)))
	}
	return strings.Join(parts, "; ")
}

// formatChangeValue stringifies one ChangeField Old/New value for display.
// encoding/json decodes every JSON number into a Go float64, and fmt.Sprint
// on a float64 the size of a byte count (e.g. 104857600) prints in
// scientific notation ("1.048576e+08") — technically correct, unreadable in
// a log. 'f'/-1 asks strconv for the shortest decimal representation with no
// exponent, which round-trips whole numbers (the overwhelming majority of
// this column's values: bytes, seconds, counts) back to plain digits.
func formatChangeValue(v any) string {
	if f, ok := v.(float64); ok {
		return strconv.FormatFloat(f, 'f', -1, 64)
	}
	return fmt.Sprint(v)
}

// humanBytes 把字节数格式化为人类可读字符串（使用 strconv 标准库）。
func humanBytes(n int64) string {
	const unit = 1024
	if n < unit {
		return strconv.FormatInt(n, 10) + " B"
	}
	div, exp := int64(unit), 0
	for x := n / unit; x >= unit; x /= unit {
		div *= unit
		exp++
	}
	val := float64(n) / float64(div)
	return strconv.FormatFloat(val, 'f', 1, 64) + " " + string("KMGTPE"[exp]) + "iB"
}
