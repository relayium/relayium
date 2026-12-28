package account

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strconv"
	"strings"
)

// confirmNoticeFor returns the banner an action's confirmation page must carry
// when the danger is a fact about the TARGET rather than about the submitted
// values. "" for every action that has none.
//
// It is separate from beforeImageFor because the two answer different questions.
// beforeImageFor answers "what would change" — and the whole point of the
// membership grant's warning is that the provider state it names is NOT
// changing: it stays exactly as authoritative, and as capable of charging, as it
// was. A field diff is the wrong shape for that; a banner above the diff is the
// right one.
func (s *Service) confirmNoticeFor(ctx context.Context, action string, form url.Values) (string, error) {
	if action != AuditUserPlanGrant {
		return "", nil
	}
	userID := strings.TrimSpace(form.Get("user_id"))
	if userID == "" {
		return "", nil
	}
	return s.providerCoexistenceNotice(ctx, userID)
}

// beforeImageFor 返回某个高危动作的前后镜像，供确认页展示 diff、供审计记录变更。
//
// 两个镜像都用**存储层原始值**（bytes / secs）。表单提交的是 MB/GB/天，
// 若在这里混用单位，确认页说"改成 1"而库里写的是 1073741824，对不上。
//
// 关键约束：这里的转换必须复用 handleAdminSettings / handleAdminUpsertPlan
// 写库时实际用的那份解析（parseSettingsForm / parsePlanForm）。绝不能另写
// 一份平行解析——两份迟早漂移，确认页显示的就不再是即将写入的值。
// pathID 是原始请求的 {id} 路径通配符（表单里没有的那半个身份）。RequireStepUp
// 从 r.PathValue("id") 拿，HandleAdminConfirm 从 pendingAction 里拿——两边必须
// 传同一个值，否则确认页显示的目标和真正执行的目标就会不是一回事。
func (s *Service) beforeImageFor(ctx context.Context, action, pathID string, form url.Values) (before, after map[string]any, target string, err error) {
	switch action {
	case auditCollectionPolicy:
		tier := form.Get("tier")
		if s.collectDB() == nil {
			return nil, nil, "", errCollectUnavailable
		}
		cur, err := collectionPolicy(ctx, s.collectDB(), tier)
		if err != nil {
			return nil, nil, "", err
		}
		next, err := parseCollectPolicy(form)
		if err != nil {
			return nil, nil, "", err
		}
		return collectImage(cur), collectImage(next), tier, nil
	case AuditSettings:
		cur := s.ResolveSettings(ctx)
		return settingsImage(cur), parseSettingsForm(form), "-", nil

	case AuditVersionPolicy:
		cur, err := s.operationalVersionPolicy(ctx)
		if err != nil {
			return nil, nil, "", err
		}
		next, err := parseOperationalVersionPolicyForm(form, cur)
		if err != nil {
			return nil, nil, "", err
		}
		before, after := versionPolicyImage(cur), versionPolicyImage(next)
		before["fleet_nodes_below"], err = s.fleetNodesBelow(ctx, cur.FleetMinimumVersion)
		if err != nil {
			return nil, nil, "", err
		}
		after["fleet_nodes_below"], err = s.fleetNodesBelow(ctx, next.FleetMinimumVersion)
		if err != nil {
			return nil, nil, "", err
		}
		return before, after, "version-policy", nil

	case AuditPlanUpsert:
		id := form.Get("id")
		before = map[string]any{}
		if p, ok, err := s.store.GetPlan(ctx, id); err != nil {
			return nil, nil, "", err
		} else if ok {
			before = planImage(p)
		}
		p, err := parsePlanForm(form)
		if err != nil {
			return nil, nil, "", err
		}
		return before, planImage(p), "plan:" + id, nil

	// These actions have no field-level "before" to diff, but the audit MUST still
	// name WHAT was touched (target) and the operative value — a bare "user.plan"
	// with target "-" can't tell you which user was moved to which plan, and a
	// "passkey.delete" with no target defeats the very forensics that feature
	// exists for. The id lives in the reconstructed form of the original request.
	case AuditUserPlan:
		return map[string]any{}, map[string]any{"plan": form.Get("plan_id")},
			"user:" + form.Get("user_id"), nil

	// The time-bounded membership grant. Unlike every other action here, its
	// "after" image is not simply the submitted form echoed back: the value that
	// matters most — the exact instant entitlement ends — is DERIVED from the
	// duration, the mode and the grant already on the account, all read against a
	// clock.
	//
	// That makes this the one action whose image is NOT the same on both of the
	// two occasions this function runs, and the difference is deliberate:
	//
	//   - At CONFIRMATION (confirmApplyInstant reports true) the instant is frozen
	//     and the write is imminent, so the image names the exact expiry, computed
	//     from the same adminGrantExpiry the write itself calls, at the same
	//     instant. That is what makes the audit's claim and the stored column the
	//     same number by construction.
	//   - On the confirmation PAGE the clock reading is speculative — the operator
	//     has not confirmed yet, and the write will use a later instant. Printing
	//     an exact expiry there would promise a timestamp the write then
	//     contradicts by however long the operator took, so the page states the
	//     ARITHMETIC instead (adminGrantExpiryPromise), which is true whenever
	//     they confirm.
	//
	// The alternative — freezing the page's instant and writing it — was rejected
	// twice over: it silently shortens the N whole days the operator asked for,
	// and for extend it anchors on a grant that may have lapsed while they were
	// reaching for their passkey.
	//
	// adminGrantExpiry is called on BOTH paths regardless, so an expiry that
	// cannot be computed at all (an overflow) is refused on the page rather than
	// surviving to the confirmation as a promise nothing can keep.
	//
	// The refusals are deliberately in front of the store read. A duration or a
	// mode the console cannot accept is rejected before anything is looked up,
	// let alone written, so an out-of-range value can never reach a mutation.
	case AuditUserPlanGrant:
		userID := strings.TrimSpace(form.Get("user_id"))
		planID := strings.TrimSpace(form.Get("plan_id"))
		mode := strings.TrimSpace(form.Get("grant_mode"))
		if userID == "" || planID == "" {
			return nil, nil, "", fmt.Errorf("%w: user_id and plan_id required", errConfirmBadRequest)
		}
		if !validAdminGrantMode(mode) {
			return nil, nil, "", fmt.Errorf("%w: %v", errConfirmBadRequest, ErrAdminGrantMode)
		}
		days, err := parseAdminGrantDays(form.Get("grant_days"))
		if err != nil {
			return nil, nil, "", fmt.Errorf("%w: %v", errConfirmBadRequest, err)
		}
		now, applying := s.confirmApplyInstant(ctx)
		cur, _, err := s.store.AdminPlanGrant(ctx, userID)
		if err != nil {
			return nil, nil, "", err
		}
		expires, err := adminGrantExpiry(mode, days, now, cur)
		if err != nil {
			return nil, nil, "", fmt.Errorf("%w: %v", errConfirmBadRequest, err)
		}
		// The exact instant only once it is the instant that will actually be
		// written; until then, the rule that produces it.
		expiresField := adminGrantExpiryPromise(mode, days)
		if applying {
			expiresField = adminGrantExpiryLabel(expires)
		}
		notice, err := s.providerCoexistenceNotice(ctx, userID)
		if err != nil {
			return nil, nil, "", err
		}
		// The "before" half reports only a grant that is STILL IN FORCE. A lapsed
		// grant is not the state this change is replacing — extend does not
		// resurrect it — and showing one as the current value would read as
		// "entitlement is being shortened" when nothing is in effect at all.
		beforePlan, beforeExpiry := "—", "—"
		if cur.Active(now) {
			beforePlan, beforeExpiry = cur.PlanID, adminGrantExpiryLabel(cur.ExpiresAt)
		}
		before = map[string]any{
			"grant_plan":       beforePlan,
			"grant_expires_at": beforeExpiry,
			// Empty rather than absent: diffFields renders a key missing from
			// "before" with a nil old value, and an account with no provider state
			// at all then shows a spurious row. With "" the row appears only when
			// there is genuinely something to warn about.
			//
			// The field is named *_unchanged because it rides in a table whose
			// every other row means "this value is being changed". The provider
			// state is the one thing on this page that is NOT — and a row an
			// operator could read as "the grant is doing something to Apple" would
			// be worse than no row at all. The audit needs the fact recorded ("was
			// there payment authority when this grant was made?"), so it stays,
			// with a name that cannot be misread.
			"provider_state_unchanged": "",
		}
		return before, map[string]any{
			"grant_plan":               planID,
			"grant_mode":               adminGrantModeLabel(mode),
			"grant_days":               days,
			"grant_expires_at":         expiresField,
			"provider_state_unchanged": notice,
		}, "user:" + userID, nil

	case AuditTokenMint:
		return map[string]any{}, map[string]any{"name": form.Get("name")},
			"token:" + form.Get("name"), nil

	// The confirmation page for an emergency release must state the three
	// things that make it different from a normal target change: the version it
	// would push, that it bypasses the staged ladder, and WHICH TRACK it hits.
	//
	// The track is the single most consequential fact of the three — "fleet"
	// means our own machines, "byo" means every user's machine — and it used to
	// be the one thing the page never said: the track lives in the path
	// wildcard, this returned target "-", and the template only renders a
	// target when it is not "-". The operator confirmed
	// "rollout.emergency / v2.0.0 / emergency: true" with no idea whose
	// machines were about to be swapped. (The inline onsubmit="confirm(...)" in
	// the panel that does name the track never runs — buildCSP emits
	// script-src 'self' 'nonce-…' with no 'unsafe-inline'/'unsafe-hashes', so
	// inline handlers are blocked. Treat it as dead; it cannot be the 二次确认.)
	//
	// So name it here, twice over: as the audit/page target, and as a diff row
	// the operator has to read past.
	case AuditRolloutEmergency:
		return map[string]any{}, map[string]any{
				"track":          pathID,
				"target_version": form.Get("version"),
				"emergency":      true,
			},
			rolloutAuditTarget(pathID), nil

	// The manual fast push's page must state the same three things, with the
	// third one different: the version, WHICH TRACK (always fleet — the route
	// has no other), and that what is being skipped is the WAITING rather than
	// the staging. "mode" is spelled out as a diff row rather than left to the
	// banner alone, because the banner is prose an operator can skim and the
	// diff table is the part they have to read past.
	case AuditRolloutFast:
		return map[string]any{}, map[string]any{
				"track":          "fleet",
				"target_version": form.Get("version"),
				"mode":           "manual-fast (one node at a time, no canary/soak wait)",
			},
			rolloutAuditTarget("fleet"), nil

	// The safe fast push's page and audit row must differ from the one above in
	// the only place the two actions differ: what happens to the canary. "mode"
	// spells out that the six-hour window is KEPT, because an operator who has
	// used the other control reads this diff table with that one in mind, and a
	// row that merely said "fast" would be read as the mode they already know.
	case AuditRolloutFastCanary:
		return map[string]any{}, map[string]any{
				"track":          "fleet",
				"target_version": form.Get("version"),
				"mode":           "canary-then-fast (canary keeps its full 6h observation window; only later nodes skip the soak)",
			},
			rolloutAuditTarget("fleet"), nil

	// The App Store product catalog. This is the one confirmable action whose
	// "before" half must NOT come from the read path the rest of the server uses:
	// SQLiteStore.AppleProductPlan is the live-only projection, and the rows an
	// operator edits here are disproportionately the ones it hides (a retired
	// mapping being brought back, a mapping whose tier was just taken off sale
	// being retired). Reading it would show an empty before-image for exactly
	// those rows — the confirmation page would describe an overwrite as a
	// creation. GetAppleProduct reads the raw row instead.
	case AuditAppleProduct:
		p, perr := parseAppleProductForm(form)
		if perr != nil {
			return nil, nil, "", perr
		}
		before = map[string]any{}
		if cur, ok, err := s.store.GetAppleProduct(ctx, p.BundleID, p.ProductID); err != nil {
			return nil, nil, "", err
		} else if ok {
			before = appleProductImage(cur)
		}
		return before, appleProductImage(p), appleProductTarget(p), nil

	// The global App Store purchase gate. One row, so the "before" half is a
	// live read of it rather than anything reconstructed from the form — and a
	// FAILED read is returned as an error rather than defaulted, because the
	// confirmation page's only job is to state what is true now: a page that
	// showed "enabled: true -> false" while the row already held false would ask
	// an operator to confirm an action that has already happened.
	case AuditApplePurchases:
		want, perr := parseApplePurchaseGateForm(form)
		if perr != nil {
			return nil, nil, "", perr
		}
		cur, cerr := s.applePurchasesEnabled(ctx)
		if cerr != nil {
			return nil, nil, "", cerr
		}
		return applePurchaseGateImage(cur), applePurchaseGateImage(want),
			applePurchaseGateTarget, nil

	// Node delete has its id in the path wildcard, not the form; HandleAdminConfirm
	// fills its target from the stashed pathID after this returns.
	default:
		return map[string]any{}, map[string]any{}, "-", nil
	}
}

// settingsImage / planImage 把结构体摊平成字段名 -> 存储层值。
// 字段名直接用数据库列名/设置键名，这样审计日志里的 field 能直接对到库里。
func planImage(p Plan) map[string]any {
	return map[string]any{
		"name":                    p.Name,
		"storage_bytes":           p.StorageBytes,
		"traffic_bytes":           p.TrafficBytes,
		"retention_secs":          p.RetentionSecs,
		"price_monthly":           p.PriceMonthly,
		"price_yearly":            p.PriceYearly,
		"sort_order":              p.SortOrder,
		"active":                  p.Active,
		"daily_quota_bytes":       p.DailyQuotaBytes,
		"stripe_price_monthly_id": p.StripePriceMonthlyID,
		"stripe_price_yearly_id":  p.StripePriceYearlyID,
	}
}

func settingsImage(s Settings) map[string]any {
	return map[string]any{
		SettingMaxFileSize:            s.MaxFileSize,
		SettingDailyQuota:             s.DailyQuota,
		SettingDefaultTTL:             s.DefaultTTL,
		SettingMaxTTL:                 s.MaxTTL,
		SettingDefaultRetention:       s.DefaultRetention,
		SettingDefaultMaxDownloads:    s.DefaultMaxDownloads,
		SettingMaxMaxDownloads:        s.MaxMaxDownloads,
		SettingStorageDiskCap:         s.StorageDiskCap,
		SettingDisableCentralFallback: s.DisableCentralFallback,
		SettingNodeTrafficDefault:     s.NodeTrafficDefault,
	}
}

// parseSettingsForm converts a settings-edit form (MB/GB/hours, as the admin
// UI submits and as settingsFormFrom in the test file renders back) into the
// storage-layer values (bytes/seconds) that get written to the settings
// table, keyed by the Setting* constants used everywhere else.
//
// This is the SAME arithmetic (mb*1024*1024, hours*3600, ...) that used to
// live inline in handleAdminSettings' `updates` slice — moved here so there
// is exactly one place that turns form units into storage units.
// handleAdminSettings calls this AFTER validating the raw form (bounds,
// default<=max, etc. — validation stays in the handler since it needs to
// produce a specific 400 message); beforeImageFor calls it directly to
// compute the after-image for the confirmation-page diff and audit log.
// Malformed numeric strings parse as 0 (ParseInt's zero value on error);
// callers that need to reject bad input validate the raw form first.
func parseSettingsForm(form url.Values) map[string]any {
	atoi := func(k string) int64 {
		n, _ := strconv.ParseInt(strings.TrimSpace(form.Get(k)), 10, 64)
		return n
	}
	// Unchecked checkboxes submit no value; present (any value) = on.
	disableCentral := strings.TrimSpace(form.Get("disable_central_fallback")) != ""
	return map[string]any{
		SettingMaxFileSize:            atoi("max_file_size_mb") * 1024 * 1024,
		SettingDailyQuota:             atoi("daily_quota_mb") * 1024 * 1024,
		SettingDefaultTTL:             atoi("default_ttl_hours") * 3600,
		SettingMaxTTL:                 atoi("max_ttl_hours") * 3600,
		SettingDefaultRetention:       atoi("default_retention"),
		SettingDefaultMaxDownloads:    atoi("default_max_downloads"),
		SettingMaxMaxDownloads:        atoi("max_max_downloads"),
		SettingStorageDiskCap:         atoi("storage_disk_cap_mb") * 1024 * 1024,
		SettingDisableCentralFallback: disableCentral,
		SettingNodeTrafficDefault:     atoi("node_traffic_default_gb") * 1024 * 1024 * 1024,
	}
}

// parsePlanForm parses and validates a plan-edit form into the Plan values
// that would be written (bytes/seconds, not the form's MB/GB/days). Shared
// by handleAdminUpsertPlan (which then does the "stay active" store check
// with the real ctx/store, and stamps UpdatedAt) and beforeImageFor (which
// needs the same after-image for the confirmation-page diff/audit, without
// writing anything). This is the exact validation/conversion that used to
// live inline in handleAdminUpsertPlan.
func parsePlanForm(form url.Values) (Plan, error) {
	id := strings.TrimSpace(form.Get("id"))
	name := strings.TrimSpace(form.Get("name"))
	nn := func(k string) (int64, bool) { // non-negative int
		n, err := strconv.ParseInt(strings.TrimSpace(form.Get(k)), 10, 64)
		return n, err == nil && n >= 0
	}
	// nnMax additionally rejects values above maxVal, so storage_mb/traffic_gb
	// can't overflow int64 once shifted (<<20/<<30) into bytes and wrap
	// negative, which would silently read back as an unlimited (<=0) cap.
	nnMax := func(k string, maxVal int64) (int64, bool) {
		n, ok := nn(k)
		return n, ok && n <= maxVal
	}
	storageMB, ok1 := nnMax("storage_mb", maxConfigMB)
	trafficGB, ok2 := nnMax("traffic_gb", maxConfigMB)
	retDays, ok3 := nnMax("retention_days", maxRetentionDays)
	pm, ok4 := nn("price_monthly_cents")
	py, ok5 := nn("price_yearly_cents")
	sort, ok6 := nn("sort_order")
	// daily_quota_mb: 0 是有意义的取值（= 回落到全局「每账号每日额度」设置），
	// 所以这里必须用 nnMax/nn 这类接受 0 的解析，绝不能换成要求 > 0 的那种。
	dailyQuotaMB, ok7 := nnMax("daily_quota_mb", maxConfigMB)
	active := form.Get("active") == "1"
	// Stripe price ids are free-form strings (e.g. "price_1AbCDe...") assigned
	// by the operator after creating Prices in the Stripe dashboard — no
	// numeric validation, just trim.
	stripePriceMonthlyID := strings.TrimSpace(form.Get("stripe_price_monthly_id"))
	stripePriceYearlyID := strings.TrimSpace(form.Get("stripe_price_yearly_id"))
	if id == "" || name == "" || !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7) {
		return Plan{}, errors.New("invalid plan (non-negative integers; id/name required; " +
			"storage_mb/traffic_gb/daily_quota_mb <= 1073741824; retention_days <= 36500)")
	}
	return Plan{
		ID: id, Name: name,
		StorageBytes: storageMB << 20, TrafficBytes: trafficGB << 30,
		RetentionSecs: retDays * 86400, PriceMonthly: pm, PriceYearly: py,
		SortOrder: sort, Active: active,
		StripePriceMonthlyID: stripePriceMonthlyID,
		StripePriceYearlyID:  stripePriceYearlyID,
		DailyQuotaBytes:      dailyQuotaMB << 20,
	}, nil
}
