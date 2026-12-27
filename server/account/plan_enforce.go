package account

import (
	"context"
	"errors"
	"fmt"
)

// freePlanFallback is the in-memory Free tier used when a user's plan_id can't
// be resolved (missing row, DB blip). Matches defaultPlans()[0] so enforcement
// never crashes and never silently grants unlimited quota.
//
// It must stay a verbatim copy of defaultPlans()[0] — do NOT normalize
// individual fields here. An earlier draft zeroed DailyQuotaBytes so an
// unresolvable tier would defer to the global setting; that looked prudent but
// silently absorbed a bad Free seed value, turning a loud test failure into a
// behaviour split between users with and without a plans row. The Free tier's
// "inherit the global daily quota" property belongs in defaultPlans() (where
// it's asserted by TestFreePlanFollowsGlobalDailyQuota), not in a fixup here.
func freePlanFallback() Plan { return defaultPlans()[0] }

// planForUser resolves a user's billing tier. A genuine not-found falls back to
// Free with a nil error (a user with a bogus plan_id is legitimately Free); a
// real store error is propagated so the over* gates can fail OPEN rather than
// silently enforcing the Free cap against a paid user during a DB blip.
//
// The tier it resolves is the EFFECTIVE one: effectivePlanID applies a live
// administrator grant on top of the provider projection, and stops applying it
// the instant the grant expires — the same lazy, clock-driven reconciliation
// LapseAppleSubscription already performs just above, and for the same reason.
// Neither needs a sweep to be correct.
func (s *Service) planForUser(ctx context.Context, userID string) (Plan, error) {
	if lapser, ok := s.Store().(interface {
		LapseAppleSubscription(context.Context, string, int64) error
	}); ok {
		if err := lapser.LapseAppleSubscription(ctx, userID, s.now().Unix()); err != nil {
			return freePlanFallback(), err
		}
	}
	u, err := s.Store().GetUserByID(ctx, userID)
	if err != nil {
		if err == ErrNotFound {
			return freePlanFallback(), nil
		}
		return freePlanFallback(), err
	}
	p, ok, err := s.Store().GetPlan(ctx, s.effectivePlanID(ctx, u))
	if err != nil {
		return freePlanFallback(), err
	}
	if !ok {
		return freePlanFallback(), nil
	}
	return p, nil
}

// dailyQuotaFor 给出 userID 当前档位的 24 小时上传额度。档位没配（<= 0）时回落
// 到全局 SettingDailyQuota——存量 plans 行都是 0，这让迁移后的行为保持不变。
func (s *Service) dailyQuotaFor(ctx context.Context, userID string) (int64, error) {
	plan, err := s.planForUser(ctx, userID)
	if err != nil {
		return 0, err
	}
	if plan.DailyQuotaBytes > 0 {
		return plan.DailyQuotaBytes, nil
	}
	return s.ResolveSettings(ctx).DailyQuota, nil
}

// currentMonthTraffic sums a user's staged upload+download (usage_monthly) plus
// billable relay (usage_events) for the current month.
func (s *Service) currentMonthTraffic(ctx context.Context, userID string) (int64, error) {
	now := s.Now().Unix()
	period := periodOf(now)
	upDown, err := s.Store().UserMonthlyUpDown(ctx, userID, period)
	if err != nil {
		return 0, err
	}
	monthStart, _ := monthRange(period)
	relay, err := s.Store().UserRelayedSince(ctx, userID, monthStart)
	if err != nil {
		return 0, err
	}
	return upDown + relay, nil
}

// monthlyTrafficCap 返回用户当月的流量上限。通常就是其档位的整月 cap；只有当
// 本月改过档时，才把当月拆成若干段、每段按 cap × 该段占全月的比例相加（写侧
// 见 accrueQuotaTx）。返回值 <= 0 表示"无限"，与 overTraffic/overStorage 的既
// 有约定一致。
//
// 这里没有复用 planForUser：分段计算既要档位也要用户行上的三个配额字段，而
// planForUser 只返回 Plan。错误处理沿用同一条原则——真实的 store 错误往上传，
// 让门 fail-open；查不到的用户/档位才回落到 Free。
func (s *Service) monthlyTrafficCap(ctx context.Context, userID string) (int64, error) {
	u, err := s.Store().GetUserByID(ctx, userID)
	if err != nil {
		if err == ErrNotFound {
			return freePlanFallback().TrafficBytes, nil
		}
		return 0, err
	}
	// The EFFECTIVE tier, for the same reason planForUser uses it: a live
	// administrator grant must raise this month's traffic ceiling too, or the
	// account would hold a granted tier everywhere except the one cap users
	// actually run into.
	//
	// The quota SEGMENTATION below is deliberately left alone. A grant writes no
	// quota columns and cuts no segment (see GrantAdminPlan), so an account that
	// has not changed tier this month gets the granted tier's full nominal
	// allowance, and one that has keeps whatever it had already accrued. Both are
	// the conservative reading: the grant never retroactively enlarges a segment
	// that has already been metered.
	plan, ok, err := s.Store().GetPlan(ctx, s.effectivePlanID(ctx, u))
	if err != nil {
		return 0, err
	}
	if !ok {
		plan = freePlanFallback()
	}

	period := periodOf(s.Now().Unix())
	// 本月没改过档（含全部存量用户，三列都是零值）→ 整月满额。
	if u.QuotaAccruedPeriod != period {
		return plan.TrafficBytes, nil
	}
	// 无限档不参与比例计算，否则会被算成一个有限的小数字。
	if plan.TrafficBytes <= 0 {
		return plan.TrafficBytes, nil
	}

	segStart, monthStart, monthEnd := segmentBounds(period, u.PlanStartedAt)
	monthSecs := monthEnd - monthStart
	segSecs := monthEnd - segStart
	// prorate 自带 segSecs<=0/monthSecs<=0 的守卫（返回0），但那两种退化情况
	// 下这里的语义是"当前段没有额外贡献"，不是"cap是0"——所以不能直接把
	// prorate 的返回值当作最终 cap，还是要落到 accrued 之上。monthRange 解析
	// 失败（period 格式错）时 monthStart==monthEnd==0，segSecs 会是 0，prorate
	// 照样返回0，结果自然退化成只剩 accrued，语义不变。
	return u.QuotaAccruedBytes + prorate(plan.TrafficBytes, segSecs, monthSecs), nil
}

// remainingTraffic 返回 userID 当月还剩多少流量字节。unlimited=true 表示该项没有
// 上限（cap <= 0），此时 remaining 无意义。剩余量可能为负（改档后额度缩水等），
// 由调用方自行 clamp。
//
// overTraffic 就建在它上面，两者共用同一个 monthlyTrafficCap（含月中改档的分段
// 折算）和同一个 currentMonthTraffic——不要在别处另算一份"剩余流量"，那必然会
// 和分段折算走散。
func (s *Service) remainingTraffic(ctx context.Context, userID string) (remaining int64, unlimited bool, err error) {
	cap, err := s.monthlyTrafficCap(ctx, userID)
	if err != nil {
		return 0, false, err
	}
	if cap <= 0 {
		return 0, true, nil
	}
	used, err := s.currentMonthTraffic(ctx, userID)
	if err != nil {
		return 0, false, err
	}
	return cap - used, false, nil
}

// trafficAllowanceSpent answers the STATE question: is userID's effective
// monthly combined traffic allowance gone right now? Unlimited plans are never
// spent; anything else is spent once nothing is left, INCLUDING exactly zero.
//
// It is a different question from overTraffic, which is a FIT check — "will
// `add` more bytes go through" — and answers `add > remaining`. With add == 0
// those two disagree at exactly one point, remaining == 0, where the fit check
// says yes (a zero-byte write does fit in zero bytes) and this says spent. That
// point is not academic: it is where the meter lands when a transfer ends
// exactly on the cap, and it is what the product tells the user is "gone".
//
// Use this one for every gate whose question is "does this account still have a
// cross-network path at all" — the pre-mint refusal, the TURN credential gate,
// the room-admission traffic leg — so the answer the user is shown and the
// answer each gate enforces cannot differ by a byte. Use overTraffic where a
// real byte count is being weighed (upload init, finalize, download).
//
// Errors come back to the caller untouched. Every caller of this fails OPEN, and
// each does so in its own words (a log line here, a 200 there), so this must not
// decide that for them by folding a read error into `false`.
func (s *Service) trafficAllowanceSpent(ctx context.Context, userID string) (bool, error) {
	remaining, unlimited, err := s.remainingTraffic(ctx, userID)
	if err != nil || unlimited {
		return false, err
	}
	return remaining <= 0, nil
}

// --- Strict (fail-closed) variants, for renewal only ---------------------
//
// Renewal has to answer "may this account have ANOTHER hour of paid relay",
// with an existing credential still running. Every read below therefore reports
// its failure instead of substituting a default, because the alternative is
// extending paid relay on a question nobody answered.
//
// The originals above are untouched and keep every caller they have. These are
// separate functions rather than a policy flag threaded through the existing
// chain for the reason the settings variant is: a shared body with a switch is
// how one caller quietly acquires the other's behaviour.

// effectivePlanIDStrict is effectivePlanID with its plan reads reported.
//
// The original folds a GetPlan failure into the user's own tier. That is a
// reasonable default for a display or a fit check — the account keeps the plan
// it is recorded as having — but for renewal it means the CAP is computed from
// a tier nobody confirmed, in either direction: an unreadable admin grant
// silently under-reads the allowance, and an unreadable current plan silently
// decides the grant outranks it.
func (s *Service) effectivePlanIDStrict(ctx context.Context, u User) (string, error) {
	g := u.AdminGrant()
	if !g.Active(s.Now().Unix()) {
		return u.PlanID, nil
	}
	granted, grantedOK, err := s.Store().GetPlan(ctx, g.PlanID)
	if err != nil {
		return "", fmt.Errorf("granted plan %s: %w", g.PlanID, err)
	}
	current, currentOK, err := s.Store().GetPlan(ctx, u.PlanID)
	if err != nil {
		return "", fmt.Errorf("current plan %s: %w", u.PlanID, err)
	}
	// A grant naming a plan that does not exist is not an error — it is an
	// expired or mistyped grant, and the account keeps its own tier, exactly as
	// the original decides it.
	if grantedOK && planRankOf(granted, true).higherThan(planRankOf(current, currentOK)) {
		return granted.ID, nil
	}
	return u.PlanID, nil
}

// monthlyTrafficCapStrict is monthlyTrafficCap with the effective-tier read
// reported rather than swallowed.
//
// The segmentation arithmetic is NOT reimplemented here: it is the same
// expression, in the same order, reading the same columns. Only the two lookups
// differ, so a future change to how a month is prorated lands in one place and
// this one keeps agreeing with it by construction.
func (s *Service) monthlyTrafficCapStrict(ctx context.Context, userID string) (int64, error) {
	u, err := s.Store().GetUserByID(ctx, userID)
	if err != nil {
		// Including ErrNotFound. The original falls back to Free for a user it
		// cannot find, which is right for a gate whose subject may legitimately
		// be gone; renewal has already established this account exists, so not
		// finding it here is a race or a corruption, not a free tier.
		return 0, fmt.Errorf("user: %w", err)
	}
	planID, err := s.effectivePlanIDStrict(ctx, u)
	if err != nil {
		return 0, err
	}
	plan, ok, err := s.Store().GetPlan(ctx, planID)
	if err != nil {
		return 0, fmt.Errorf("plan %s: %w", planID, err)
	}
	if !ok {
		plan = freePlanFallback()
	}
	period := periodOf(s.Now().Unix())
	if u.QuotaAccruedPeriod != period {
		return plan.TrafficBytes, nil
	}
	if plan.TrafficBytes <= 0 {
		return plan.TrafficBytes, nil
	}
	segStart, monthStart, monthEnd := segmentBounds(period, u.PlanStartedAt)
	return u.QuotaAccruedBytes + prorate(plan.TrafficBytes, monthEnd-segStart, monthEnd-monthStart), nil
}

// trafficAllowanceSpentStrict is trafficAllowanceSpent with every nested read
// reported. Unlimited plans are never spent; anything else is spent once
// nothing is left, including exactly zero — the same boundary, evaluated over
// reads that cannot silently default.
func (s *Service) trafficAllowanceSpentStrict(ctx context.Context, userID string) (bool, error) {
	cap, err := s.monthlyTrafficCapStrict(ctx, userID)
	if err != nil {
		return false, err
	}
	if cap <= 0 {
		return false, nil // unlimited
	}
	used, err := s.currentMonthTraffic(ctx, userID)
	if err != nil {
		return false, fmt.Errorf("month-to-date: %w", err)
	}
	return cap-used <= 0, nil
}

// overTraffic reports whether userID's month-to-date traffic plus add exceeds
// their monthly traffic allowance. A non-positive cap means "unlimited".
//
// This is the fit check, and its `add > remaining` contract is unchanged: a gate
// asking whether an allowance is SPENT wants trafficAllowanceSpent instead.
func (s *Service) overTraffic(ctx context.Context, userID string, add int64) (bool, error) {
	remaining, unlimited, err := s.remainingTraffic(ctx, userID)
	if err != nil {
		return false, err
	}
	if unlimited {
		return false, nil
	}
	// used+add > cap ⟺ add > cap-used，与改写前逐字等价。
	return add > remaining, nil
}

// remainingStorage 返回 userID 还能再存多少字节。unlimited=true 表示档位没有存储
// 上限。同上：overStorage 建在它上面，保证两条路读的是同一个 cap 和同一个 used。
func (s *Service) remainingStorage(ctx context.Context, userID string) (remaining int64, unlimited bool, err error) {
	plan, err := s.planForUser(ctx, userID)
	if err != nil {
		return 0, false, err
	}
	if plan.StorageBytes <= 0 {
		return 0, true, nil
	}
	used, err := s.Store().CurrentStorage(ctx, userID, s.Now().Unix())
	if err != nil {
		return 0, false, err
	}
	return plan.StorageBytes - used, false, nil
}

// overStorage reports whether userID's current live storage plus add exceeds
// their plan's storage cap. A non-positive cap means "unlimited".
func (s *Service) overStorage(ctx context.Context, userID string, add int64) (bool, error) {
	remaining, unlimited, err := s.remainingStorage(ctx, userID)
	if err != nil {
		return false, err
	}
	if unlimited {
		return false, nil
	}
	return add > remaining, nil
}

// remainingDailyQuota 返回 userID 滚动 24 小时窗口内还剩多少上传额度。
//
// 这里没有 unlimited 出口：日额度 <= 0 在既有语义里是"什么都传不了"，不是"无限"
// ——上传把 quota 原样放进 StoredFile.QuotaCharge，由对象插入事务判 used+bytes > quota，
// quota=0 时任何字节都会被拒。所以这里也不能把 0 解释成无限。
func (s *Service) remainingDailyQuota(ctx context.Context, userID string) (int64, error) {
	quota, err := s.dailyQuotaFor(ctx, userID)
	if err != nil {
		return 0, err
	}
	used, err := s.Store().UserUploadedSince(ctx, userID, s.Now().Unix()-dayWindow)
	if err != nil {
		return 0, err
	}
	return quota - used, nil
}

// overGlobalStorage reports whether total live storage plus add exceeds the
// global logical cap (SettingStorageDiskCap). cap<=0 disables the check.
func (s *Service) overGlobalStorage(ctx context.Context, add int64) (bool, error) {
	cap := s.ResolveSettings(ctx).StorageDiskCap
	if cap <= 0 {
		return false, nil
	}
	used, err := s.Store().GlobalStorageUsed(ctx, s.Now().Unix())
	if err != nil {
		return false, err
	}
	return used+add > cap, nil
}

// persistStoredFile commits a stored file to the store. For billable
// (central-stored) uploads it is the AUTHORITATIVE, fail-closed storage gate:
// it resolves the owner's plan cap and the global disk cap and enforces both
// atomically inside CreateStoredFileWithinStorageCaps, so concurrent uploads
// cannot race past the caps the way the cheap pre-write over* checks (which
// fail open) allow. Own-node uploads (enforceCaps=false) skip caps entirely —
// they land on the user's own disk and are never metered against a plan.
//
// A billable upload also hands its daily-quota debit in as f.QuotaCharge; the
// same transaction writes it (and refuses with Reason "quota" before either cap
// when it would not fit), so an object and its debit land or fail together.
//
// Returns a StoredFileWrite whose Reason is "" on success and "quota" (daily
// quota), "storage" (owner cap) or "global" (disk cap) when a gate is hit, or a
// non-nil err on a real store failure (caller 500s and drops the blob — never
// admits an upload against an unknown cap). Its ExpiresAt is what the row
// actually landed with, which for a pair-room object is decided by the store
// rather than by f (StoredFileWrite).
//
// A PAIR-ROOM object takes the capped call whether or not caps apply to it, with
// the caps simply switched off when they do not (a non-positive cap is already
// "no check", so neither cap query runs and an own-node upload stays exactly as
// exempt as it was). That is deliberate: the deadline such an object lands with
// is decided inside that transaction, and letting the uncapped path reach the
// insert by a different route is how "which door did this upload come in
// through" became something an object's expiry could depend on.
func (s *Service) persistStoredFile(ctx context.Context, f StoredFile, enforceCaps bool) (StoredFileWrite, error) {
	// A daily-quota debit belongs to a billable upload, and only the capped
	// transaction writes one (StoredFile.QuotaCharge). A charge arriving with
	// enforceCaps=false is a caller bug; the uncapped door would drop it and
	// admit a free object, so refuse instead — the caller then fails closed.
	if f.QuotaCharge != nil && !enforceCaps {
		return StoredFileWrite{}, errors.New("persistStoredFile: a daily-quota charge requires the capped insert")
	}
	if !enforceCaps && f.PairRoomID == "" && f.Purpose != collectionPurpose {
		return StoredFileWrite{ExpiresAt: f.ExpiresAt}, s.Store().CreateStoredFile(ctx, f)
	}
	var userCap, globalCap int64
	if enforceCaps {
		plan, err := s.planForUser(ctx, f.UserID)
		if err != nil {
			return StoredFileWrite{}, err
		}
		userCap, globalCap = plan.StorageBytes, s.ResolveSettings(ctx).StorageDiskCap
	}
	return s.Store().CreateStoredFileWithinStorageCaps(ctx, f, s.Now().Unix(), userCap, globalCap)
}

// uploadWriteCap bounds how many bytes a single-shot BILLABLE upload may stream
// to disk before the authoritative post-write gates run. The cheap pre-gate only
// trusts a client-declared Content-Length, so a chunked or understated length
// sails through it and would otherwise let a client write a full MaxFileSize
// (1 GiB) blob just to have it rejected and dropped — disk-churn DoS. Cap the
// write at the tightest of maxFileSize, the remaining daily quota, and the
// remaining storage, each with a minBillableBytes slack so an upload exactly at
// a limit isn't truncated. A store-read error leaves that dimension uncapped
// (fail open — the authoritative gates still reject over-limit uploads on the
// real byte count); the floor keeps a quota-exhausted user from churning more
// than one minimum object.
func (s *Service) uploadWriteCap(ctx context.Context, userID string, maxFileSize int64) int64 {
	cap := maxFileSize
	if rem, err := s.remainingDailyQuota(ctx, userID); err == nil {
		if c := rem + minBillableBytes; c < cap {
			cap = c
		}
	}
	if rem, unlimited, err := s.remainingStorage(ctx, userID); err == nil && !unlimited {
		if c := rem + minBillableBytes; c < cap {
			cap = c
		}
	}
	if cap < minBillableBytes {
		cap = minBillableBytes
	}
	return cap
}

// planRetentionCap returns the user's plan retention ceiling in seconds (0 = no
// plan cap; the global clampTTL still applies).
func (s *Service) planRetentionCap(ctx context.Context, userID string) int64 {
	p, err := s.planForUser(ctx, userID)
	if err != nil {
		// Fail OPEN (no cap): a transient plan-read error must not silently clamp a
		// paying user's file to the free-tier retention — it would expire early with
		// no signal. Matches the over* gates' fail-open stance; 0 means "no cap".
		return 0
	}
	return p.RetentionSecs
}
