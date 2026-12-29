package account

import (
	"net/http"
	"net/url"
	"path"
	"strings"
)

// The admin console was written in Chinese only. That is a real gap for the
// self-hosters this project invites — the install guide, the CLI and the whole
// site are in nine languages, and then /admin is in one.
//
// Two decisions shape how it is fixed here:
//
//   - THE KEY IS THE CHINESE STRING. Not "admin.login.title". A missing entry
//     therefore falls back to the text that is on the page today, so a partial
//     translation is always shippable and can never render a blank label or a
//     raw key at a self-hoster. Extracting to symbolic keys first would have
//     meant one enormous commit that is correct or broken with nothing in
//     between, on a surface that includes rollout controls and a step-up
//     confirmation page.
//   - THE LANGUAGE COMES FROM Accept-Language, with no new configuration. The
//     browser already states the operator's preference. Adding RELAYIUM_ADMIN_LANG
//     would be one more key to document, test and get wrong, to answer a question
//     the request already answers.
//
// Only English is added: it is the language that unblocks everyone who does not
// read Chinese. More can follow the same shape.

// adminEN maps the console's Chinese source strings to English. Anything absent
// falls through to the Chinese, by design — see the note above.
var adminEN = map[string]string{
	// Passkey-only admin sign-in and terminal-approved enrollment.
	"Relayium Admin · 添加 passkey": "Relayium Admin · Add a passkey",
	"passkey 已创建，正在等待终端批准。请核对下面的指纹，然后在服务器上运行：":            "The passkey was created and is waiting for approval at the terminal. Check the fingerprint below, then run this on the server:",
	"刚用 passkey 确认过，此次操作仍在 60 秒宽限期内，免再确认 —— 但请确认上面的改动无误。": "You confirmed with your passkey moments ago, so this action is inside the 60-second grace window and needs no new confirmation — but check the changes above.",
	"创建失败，请重试。": "Creating the passkey failed; please try again.",
	"只有终端里显示的指纹与这里完全一致时才批准。批准前这枚 passkey 无法登录；链接过期后需要重新生成。":      "Approve only if the fingerprint shown in the terminal matches this one exactly. Until it is approved this passkey cannot sign in; if the link expires, generate a new one.",
	"后台只能用 passkey 登录，目前还没有注册任何 passkey。":                        "The admin console accepts passkeys only, and no passkey is registered yet.",
	"在服务器上以服务账户运行下面的命令，生成一次性注册链接；在浏览器里创建 passkey 后，回到终端核对指纹并批准。": "On the server, run the command below as the service account to get a one-time enrollment link; after creating the passkey in your browser, return to the terminal, check the fingerprint and approve it.",
	"在这台设备上创建 passkey": "Create a passkey on this device",
	"已取消。可以再点一次重试。":    "Cancelled. You can press the button again to retry.",
	"已取消，或这台设备上没有可用的 passkey。要添加这台设备，请在服务器上运行 relayium-server admin enroll start。": "Cancelled, or this device has no usable passkey. To add this device, run relayium-server admin enroll start on the server.",
	"指纹": "Fingerprint",
	"没有已注册的 passkey，这项高危操作无法确认。请先在服务器上用 relayium-server admin enroll start 注册 passkey。": "No passkey is registered, so this high-risk action cannot be confirmed. Enroll a passkey on the server first with relayium-server admin enroll start.",
	"添加后台 passkey": "Add an admin passkey",
	"登录失败，请重试。":    "Sign-in failed; please try again.",
	"这个浏览器不支持 passkey，请换一个支持 passkey 的浏览器或设备。":                                                    "This browser does not support passkeys. Use a browser or device that does.",
	"这个浏览器不支持 passkey，请换一个支持 passkey 的浏览器或设备登录。":                                                  "This browser does not support passkeys. Sign in from a browser or device that does.",
	"这个页面由服务器上的 relayium-server admin enroll start 命令生成的一次性链接打开。创建的 passkey 在你回到终端核对指纹并批准之前不能登录。": "This page is opened from a one-time link printed by relayium-server admin enroll start on the server. The passkey you create cannot sign in until you check its fingerprint and approve it at the terminal.",
	"这台设备上已经有一枚后台 passkey，无需重复添加。":                                                                "This device already holds an admin passkey; there is no need to add another.",
	"这里只读。添加或撤销 passkey、强制登出所有会话，只能在服务器上用 relayium-server admin 命令完成——浏览器（包括已登录的会话）无法增删凭据。":       "Read-only. Adding or revoking passkeys and signing out every session can only be done on the server with the relayium-server admin command — no browser, not even a signed-in one, can add or remove credentials.",
	"链接不完整：请完整打开终端打印的注册链接（包括 # 之后的部分）。":                                                           "The link is incomplete: open the full enrollment link printed by the terminal, including the part after #.",
	"读取该轨道状态失败，控制按钮已隐藏（另一条轨道不受影响）。":                                                               "Could not read this track's state, so its controls are hidden (the other track is unaffected).",
	"紧急发布中（已跳过分批）": "Emergency release in progress (batching skipped)",
	"设定目标版本":       "Set target version",
	"暂停":           "Pause",
	"继续":           "Resume",
	"回滚":           "Roll back",
	"紧急发布":         "Emergency release",
	"手动快速发布":       "Manual fast push",
	"手动快速发布中（仍逐台，不设观察窗）": "Manual fast push in progress (still one node at a time, no observation window)",
	"手动快速发布的版本":          "Version for the manual fast push",
	"立刻开始一轮机队发布：不设观察窗、节点之间不等待，但仍一次一台，任一台没有回报成功即中止。仅适用于机队已经完整观察过的版本": "Start a fleet rollout now: no observation window and no wait between nodes, but still one node at a time, and it halts as soon as a node does not report success. Only for a version some fleet node has already carried through a full observation window",
	"⚠ 手动快速发布：跳过 canary 观察窗与节点之间的等待，立刻开始发布":                         "⚠ Manual fast push: skips the canary observation window and the wait between nodes, and starts rolling immediately",
	// 安全快速发布 (canary-then-fast): the entry point for a version the fleet has
	// never run. Every string here has to be readable next to the manual-fast one
	// above without the two blurring together — the whole point of the pair is
	// that one keeps the canary's six hours and the other does not.
	"安全快速发布（保留首台观察窗）":            "Safe fast push (keeps the canary's window)",
	"安全快速发布中（首台保留完整观察窗，之后逐台不等待）": "Safe fast push in progress (the canary keeps its full observation window; after it, one node at a time with no wait)",
	"安全快速发布的版本":                  "Version for the safe fast push",
	"立刻开始一轮机队发布：第一台完整保留 6 小时观察窗并且必须回报成功，之后的节点之间不再等待；仍一次一台，任一台没有回报成功即中止":                                           "Start a fleet rollout now: the first node keeps its full 6-hour observation window and must report success; after it there is no wait between nodes. Still one node at a time, and it halts as soon as a node does not report success",
	"安全快速发布：保留第一台的完整 canary 观察窗，只去掉其后节点之间的等待":                                                                     "Safe fast push: keeps the first node's full canary observation window, and drops only the wait between the nodes after it",
	"第一台不加速：它保留完整的 6 小时观察窗，并且必须明确回报成功、运行的确实是目标版本，才算过关。只有首台过窗之后，后面的节点之间才不再等待。":                                     "The first node is NOT accelerated: it keeps the full 6-hour observation window and must explicitly report success while actually running the target version. Only once it has cleared that window do the nodes after it stop waiting between updates.",
	"全程仍然逐台进行：一次只更新一台节点，每台都要自己校验签名、安装、重启并通过健康检查，并回报成功，队列才会继续下一台。失败、回滚、跳过、拿不到产物、掉心跳或超时都会立刻中止本次发布，后面的节点不会被下发。":      "It stays one node at a time throughout: each node verifies the release signature, installs, restarts, passes its own health check and REPORTS SUCCESS before the queue moves on. A failure, rollback, skip, unobtainable artifact, lost heartbeat or timeout halts this rollout immediately and no later node is commanded.",
	"仍然逐台进行：一次只更新一台节点，每台都要自己校验签名、安装、重启并通过健康检查，并回报成功，队列才会继续下一台。只有「成功」才算过关：失败、回滚、跳过、拿不到产物或超时都会立刻中止本次发布，后面的节点不会被下发。": "Still one node at a time: each node verifies the release signature, installs, restarts, passes its own health check and REPORTS SUCCESS before the queue moves on. Only success counts: a failure, rollback, skip, unobtainable artifact or timeout halts this rollout immediately and no later node is commanded.",
	"节点":                    "Node",
	"状态":                    "Status",
	"当前版本":                  "Current version",
	"更新结果":                  "Update result",
	"从版本":                   "From version",
	"下发时间(UTC)":             "Dispatched (UTC)",
	"本批次":                   "This batch",
	"重试":                    "Retry",
	"该轨道下暂无节点":              "No nodes on this track yet",
	"Relayium Admin · 确认操作": "Relayium Admin · Confirm action",
	"请确认这项操作":               "Confirm this action",
	"动作：":                   "Action:",
	"⚠ 紧急发布：跳过金丝雀与分批，整条轨道一次性放行": "⚠ Emergency release: skips the canary and batching, releasing the whole track at once",
	"字段": "Field",
	"原值": "Old value",
	"新值": "New value",
	"该操作没有逐字段的差异可展示，请确认操作本身无误。": "This action has no field-by-field diff to show. Check that the action itself is what you intended.",
	"用你注册的 passkey 确认这项操作。":     "Confirm this action with your registered passkey.",
	"用 passkey 确认执行":            "Confirm with a passkey",
	"确认执行":                      "Confirm",
	"取消":                        "Cancel",
	"后台概览":                      "Overview",
	"用户":                        "Users",
	"机队":                        "Fleet",
	"版本策略":                      "Version policy",
	"审计日志":                      "Audit log",
	"退出":                        "Sign out",
	"忽略此版本":                     "Ignore this version",
	"撤销":                        "Undo",
	"尚未成功检查过":                   "No successful check yet",
	"前往该轨面板处理 ↓":                "Go to that track's panel ↓",
	"总用户数":                      "Total users",
	"未过期暂存文件":                   "Unexpired stored files",
	"占用存储(近似)":                  "Storage used (approx.)",
	"新节点 Token（仅显示一次，请立即复制）：": "New node token (shown once — copy it now):",
	"在官方服务器上执行以下命令安装并启动节点：":   "Run this on the server to install and start the node:",
	"生成节点 Token":     "Generate node token",
	"备注 / ID":        "Label / ID",
	"区域":             "Region",
	"中继(本月/累计) / 上限": "Relayed (month / total) / cap",
	"存储 / 硬盘上限":      "Storage / disk cap",
	"盘 剩余/总量":        "Disk free / total",
	"可存储":            "Can store",
	"排空":             "Drain",
	"剩余文件 / 最早可安全卸载": "Files left / earliest safe removal",
	"版本":             "Version",
	"备注名 · 限额(GB)":   "Label · cap (GB)",
	"已卸载":            "Uninstalled",
	"恢复":             "Restore",
	"标记已移除":          "Mark removed",
	"排空中":            "Draining",
	"可以卸载了，在该机器上执行（先下载到文件、确认非空再运行——不要直接": "Safe to uninstall. On that machine run (download to a file and check it is not empty first — do not pipe",
	"等最后一个文件过期后，在该机器上执行":                 "Once the last file expires, run this on that machine",
	"卸载": "Uninstall",
	"改名": "Rename",
	"保存": "Save",
	"删除": "Delete",
	"这些不是我们的机器，是用户贡献的。排空/标记已移除只影响": "These are not our machines — users contribute them. Draining and marking removed affect only",
	"该用户自己的":      "that user's own",
	"搜索":          "Search",
	"清除":          "Clear",
	"自带节点查询失败，下表": "Bring-your-own node query failed, so the table below is",
	"不是":          "not",
	"所属用户":        "Owner",
	"最后心跳(UTC)":   "Last heartbeat (UTC)",
	"← 上一页":       "← Previous",
	"下一页 →":       "Next →",
	"翻页看到的是当前这一刻的快照：在线节点每次心跳都会重新排名，翻页不保证遍历到每一台在线节点（可能跳过或重复）。要确认某一台节点还在，请用上面的搜索定位，不要靠翻页去清点。": "Paging shows a snapshot of this moment: online nodes are re-ranked on every heartbeat, so paging is not guaranteed to visit every one (it can skip or repeat). To confirm a specific node is still there, find it with the search above rather than counting through pages.",
	"已卸载自带节点查询失败，下面": "Uninstalled bring-your-own node query failed, so what follows is",
	"备注名":           "Label",
	"创建时间(UTC)":     "Created (UTC)",
	"最后使用":          "Last used",
	"绑定节点":          "Bound node",
	"节点版本发布":        "Node releases",
	"名称":            "Name",
	"存储(MB)":        "Storage (MB)",
	"流量(GB/月)":      "Traffic (GB/month)",
	"暂存天数":          "Retention (days)",
	"每日额度(MiB)":     "Daily allowance (MiB)",
	"月付(分)":         "Monthly (cents)",
	"年付(分)":         "Yearly (cents)",
	"排序":            "Order",
	"启用":            "Enabled",
	"Stripe 月付价格ID": "Stripe monthly price ID",
	"Stripe 年付价格ID": "Stripe yearly price ID",
	"文件收集":          "File collection",
	"允许接收":          "Accept submissions",
	"临时链接数":         "Temporary links",
	"每次文件数":         "Files per submission",
	"提交次数":          "Submissions",
	"总字节数":          "Total bytes",
	"有效期（小时）":       "Lifetime (hours)",
	"每天创建数":         "New links / day",
	"每天提交数":         "Submissions / day",
	"每天字节数":         "Bytes / day",
	"并发提交数":         "Concurrent uploads",
	"固定地址按最近 24 小时计量。每日额外限制设为 0 表示不额外限制。": "Permanent addresses use a rolling 24 hours. Zero disables an additional daily limit.",
	"暂存传输设置":               "Stored-transfer settings",
	"单文件上限 (MiB)":          "Max file size (MiB)",
	"每账号每日额度 (MiB)":        "Daily allowance per account (MiB)",
	"默认有效期 (小时)":           "Default lifetime (hours)",
	"最长有效期 (小时)":           "Maximum lifetime (hours)",
	"默认保留策略":               "Default retention policy",
	"阅后即焚":                 "Burn after reading",
	"保存N天":                 "Keep N days",
	"限定次数":                 "Limited downloads",
	"默认下载次数上限":             "Default download limit",
	"下载次数上限的上限":            "Ceiling on the download limit",
	"全局存储上限 (MiB，0=无限)":    "Global storage cap (MiB, 0 = unlimited)",
	"节点默认流量上限 (GB/月，0=不限)": "Default node traffic cap (GB/month, 0 = unlimited)",
	"关闭中央兜底：无可用存储节点时上传直接失败，不再落到本站服务器磁盘": "Disable the central fallback: with no storage node available, an upload fails outright instead of landing on this server's disk",
	"保存设置": "Save settings",
	"凭据列表读取失败，请查看服务端日志": "Could not read the credential list — check the server log",
	"添加时间(UTC)":    "Added (UTC)",
	"从未使用":         "Never used",
	"尚未添加 passkey": "No passkey added yet",
	"用量月份":         "Usage month",
	"切换":           "Switch",
	"邮箱":           "Email",
	"显示名":          "Display name",
	"注册时间(UTC)":    "Registered (UTC)",
	"登录方式":         "Sign-in method",
	"设备":           "Devices",
	"上传":           "Upload",
	"下载":           "Download",
	"中继":           "Relayed",
	"当前存储占用":       "Storage in use",
	"套餐":           "Plan",
	"订阅来源":         "Subscription source",
	"分配":           "Assign",
	// Time-bounded administrator membership grants. The two warning strings are
	// the load-bearing ones: an authority is a BINDING to a payment channel, not
	// a live subscription, and the English must not quietly upgrade it into one.
	"限时会员授权":      "Timed membership grant",
	"⚠ 存在支付渠道授权：": "⚠ Payment-channel authority on record: ",
	"（仅代表账号已绑定该渠道，不代表当前有生效订阅）": " (means only that the account is bound to that channel — NOT that a subscription is currently active)",
	"到期":           "expires",
	"已过期":          "expired",
	"授权套餐":         "Grant plan",
	"天数（1-1000）":   "Days (1-1000)",
	"授权方式":         "Grant mode",
	"从现在起（替换现有授权）": "From now (replaces any existing grant)",
	"在现有未过期授权上顺延":  "Extend the current unexpired grant",
	"授权":           "Grant",
	"⚠ 该账号已存在支付渠道状态，本次授权不会改动它": "⚠ This account already has payment-provider state, and this grant does not change it",
	"Relayium Admin · 审计日志":    "Relayium Admin · Audit log",
	"全部动作":                     "All actions",
	"筛选":                       "Filter",
	"时间(UTC)":                  "Time (UTC)",
	"动作":                       "Action",
	"目标":                       "Target",
	"变更":                       "Change",
	"步进因子":                     "Step-up factor",
	"暂无记录":                     "No entries yet",
	"目标版本（vMAJOR.MINOR.PATCH）": "Target version (vMAJOR.MINOR.PATCH)",
	"回滚到的版本":                   "Version to roll back to",
	"回到该轨上一个目标版本；该版本当初已通过机队门槛，因此不受机队当前发布状态影响": "Return to this track's previous target version. That version already cleared the fleet gate, so it is unaffected by the fleet's current release state.",
	"紧急发布的版本":                     "Version to release urgently",
	"把这台重新放回发布队列；不改目标版本":          "Put this one back in the release queue without changing the target version",
	"节点备注名（如 cn-shanghai-1）":      "Node label (e.g. cn-shanghai-1)",
	"清除已卸载标记，让节点重新上线（不影响它的文件与历史）": "Clear the uninstalled mark so the node comes back online (its files and history are untouched)",
	"卸载脚本未能联系中央时的人工补救：标记为已移除":     "Manual remedy for when the uninstall script could not reach central: mark it removed",
	"节点备注名":                      "Node label",
	"流量上限 GB/月，0=用全局默认":          "Traffic cap GB/month, 0 = use the global default",
	"硬盘上限 GB，0=无限":               "Disk cap GB, 0 = unlimited",
	"搜索：节点 ID / 用户邮箱 / 备注名 / 区域": "Search: node ID / user email / label / region",
	"把这台用户节点移出服务（可恢复）":           "Take this user node out of service (reversible)",
	"清除已卸载标记（不影响它的文件与历史）":        "Clear the uninstalled mark (its files and history are untouched)",
	"每日额度(MiB)，0 = 用全局设置":        "Daily allowance (MiB), 0 = use the global setting",
	"搜索邮箱或显示名":                   "Search email or display name",
	"Relayium 后台":                "Relayium admin",
	"使用 passkey 登录":              "Sign in with a passkey",

	// Fragments that sit either side of a {{...}} interpolation, and prose
	// nodes that span lines in the source. Collapsed to one line as keys.
	"目标版本：":       "Target version:",
	"· 状态：":       "· Status:",
	"中止原因：":       "Halt reason:",
	"回滚到上一版本（":    "Roll back to the previous version (",
	"在线":          "online",
	"离线":          "offline",
	"共":           "of",
	"台，仅列出最需要关注的": "in total; only the ones that need attention are listed —",
	"台（失败 / 发布中 / 落后版本优先），其余": "of them (failed / releasing / behind, in that order), and the remaining",
	"台未显示。":      "are not shown.",
	"轨道：":        "Track:",
	"有新版本：":      "New version available:",
	"· 当前目标":     "· current target",
	"· 尚未配置发布目标": "· no release target configured yet",
	"发布":         "Release",
	"到机队":        "to the fleet",
	"机队轨上有一次发布尚未结束（目标": "A release is still open on the fleet track (target",
	"，正在发布或已暂停），此处不提供一键发布：那会中止它、清掉记录在案的发布位置并从头开始，已暂停的发布也就无法再原样继续。要改目标请到下方机队面板手动设定。": ", releasing or paused), so there is no one-click release here: it would abort that run, discard the recorded position and start over, leaving a paused release unable to resume as it was. To change the target, set it by hand in the fleet panel below.",
	"已忽略":         "ignored",
	"上次成功检查：":     "Last successful check:",
	"发布已中止：":      "Release halted:",
	"· 目标版本":      "· target version",
	"未记录中止原因":     "no halt reason recorded",
	"上传 ·":        "Upload ·",
	"下载 ·":        "Download ·",
	"中继 ·":        "Relayed ·",
	"中央本地存储":      "Central local storage",
	"（已关闭兜底）":     "(fallback disabled)",
	"官方节点（":       "Fleet nodes (",
	"正常":          "healthy",
	"取消排空":        "Cancel drain",
	"开始排空":        "Start drain",
	"个 /":         "of",
	"文件数未知，请勿卸载":  "File count unavailable. Do not uninstall.",
	"0 个 · 可随时卸载": "0 · safe to uninstall now",
	"0 个 · 可随时移除": "0 · safe to remove now",
	"查询失败，结果未知":   "query failed, result unknown",
	"没有匹配的自带节点":   "No matching bring-your-own nodes",
	"暂无用户自带节点":    "No user-contributed nodes yet",
	"没有匹配的已卸载节点":  "No matching uninstalled nodes",
	"暂无已卸载节点":     "No uninstalled nodes",
	"活跃节点 Token（": "Active node tokens (",
	"套餐（":         "Plans (",
	"Passkey 登录":  "Passkey sign-in",
	"注册用户（":       "Registered users (",
	"第":           "Page",
	"页":           "",

	// confirm() text on destructive forms. These are the last sentence an
	// operator reads before a rollback or a removal, so they are worth more than
	// their word count. Variables were moved OUT of the translated sentence
	// rather than translated around, which is how fragment translation reads
	// wrong in a language with different word order.
	"重新下发？该轨道会回到发布中。":                 "Re-dispatch? The track goes back to releasing.",
	"把机队轨的目标版本设为该版本并开始发布？":            "Set the fleet track's target to this version and start releasing?",
	"回滚到上一版本？":                        "Roll back to the previous version?",
	"暂停该轨的发布？":                        "Pause this track's release?",
	"把该轨回滚到这个版本？":                     "Roll this track back to this version?",
	"继续该轨的发布？将从头重新分批。":                "Resume this track's release? Batching restarts from the beginning.",
	"撤销该 Token？":                      "Revoke this token?",
	"删除该官方节点？":                        "Delete this fleet node?",
	"恢复该节点？它会重新进入放置/ICE/直连下载。":        "Restore this node? It re-enters placement, ICE and direct downloads.",
	"恢复该用户节点？它会重新进入该用户的放置池/ICE/直连下载。": "Restore this user node? It re-enters that user's placement pool, ICE and direct downloads.",
	"标记该用户节点已卸载？它会退出该用户的放置池/ICE/直连下载，文件与历史保留，可随时用「恢复」撤销。":                     "Mark this user node uninstalled? It leaves that user's placement pool, ICE and direct downloads. Files and history are kept, and Restore undoes it at any time.",
	"手动标记该节点已卸载？用于卸载脚本联系不到中央、来不及自动登记的情况；节点会退出放置/ICE/直连下载，文件与历史保留，可随时用「恢复」撤销。": "Mark this node uninstalled by hand? For when the uninstall script could not reach central in time. The node leaves placement, ICE and direct downloads. Files and history are kept, and Restore undoes it at any time.",

	// Passkey script messages. Same JS-string context as the confirm() text, and
	// covered by the same escaping test.
	"服务器错误 ":    "Server error ",
	"验证失败（服务器 ": "Verification failed (server ",
	"这台设备不支持 passkey，请在注册了 passkey 的设备上确认。": "This device does not support passkeys. Confirm on a device where one is registered.",
	"已取消，或这台设备上没有可用的 passkey。":              "Cancelled, or this device has no usable passkey.",
	"验证失败，请重试。":                             "Verification failed. Try again.",

	// Text that used to be interleaved with {{if}}/{{else}}. The branches were
	// restructured so each holds a whole clause, rather than translating a
	// sentence in pieces whose order only works in Chinese.
	"进度：":        "Progress:",
	"台已在目标版本":    "on the target version",
	"正在更新：":      "Updating:",
	"当前批次：":      "Current batch:",
	"未开批":        "not started",
	"本阶段开始：":     "Stage started:",
	"自带节点（用户机器）": "Bring-your-own nodes (user machines)",
	"已卸载的自带节点":   "Uninstalled bring-your-own nodes",
	"查询失败":       "query failed",
	"(新增)":       "(added)",
	"匹配：":        "Matching:",
	"这些用户节点已被标记卸载，已退出对应用户的放置池/ICE/直连下载。如果是误操作或卸载脚本没跑完整，用「恢复」撤销——不影响它的文件与历史。": "These user nodes are marked uninstalled and have left that user's placement pool, ICE and direct downloads. If that was a mistake, or the uninstall script did not finish, Restore undoes it — files and history are untouched.",

	// Remaining inline fragments around <b>/<code> emphasis.
	"目标：": "Target:",
	"链接一旦暂时不可达，这种管道写法会让整条命令": "if the link is briefly unreachable, piping like that makes the whole command",
	"看起来成功":     "look like it worked",
	"实际什么都没做）：": "while doing nothing):",
	"放置池与直连下载，机器本身仍在用户手里运行；先看清": "placement pool and direct downloads; the machine itself keeps running in the user's hands. Check",
	"剩余文件": "files left",
	"再动手，节点上的文件没有副本。": "before acting — the files on that node have no replica.",
	"没有匹配": "no matches",
	"的结果——是这次查询没跑成功。请查看服务端日志后重试；在确认之前不要据此认定某台节点不存在。": " — the query itself failed. Check the server log and retry; do not conclude a node is gone until you have.",
	"的结果。请查看服务端日志后重试。": " result. Check the server log and retry.",

	// App Store 商品目录。这一节的英文必须把"这张表不负责开启校验"说清楚：
	// 一个只读到"生效中"的操作员，很容易以为写完映射购买就能走通了。
	"App Store 商品目录": "App Store product catalog",
	"决定「哪个 App Store 商品对应哪个套餐」。这张表不会打开购买校验：校验器由服务器启动时的配置文件决定，没有配置时购买接口一律返回 503，这里写什么都一样。「生效中」只表示映射本身和套餐都在售。": "Decides which App Store product grants which plan. This table does NOT switch purchase verification on: the verifier comes from the server's startup configuration file, and with none configured the purchase endpoint answers 503 no matter what is in here. \"Live\" only means the mapping itself and its plan are both on sale.",
	"商品目录读取失败，请查看服务端日志（这不等于「没有映射」）；读取恢复前不提供编辑入口":                                                             "Could not read the product catalog — check the server log. This is NOT the same as \"there are no mappings\". No editing is offered until the read works: a write here is an upsert, and without the catalog nothing can tell whether a key already has a row.",
	"商品 ID":        "Product ID",
	"周期":           "Cycle",
	"更新时间(UTC)":    "Updated (UTC)",
	"生效中":          "Live",
	"已停用":          "Retired",
	"套餐不存在":        "No such plan",
	"套餐已下架，购买会被拒绝": "Plan is off sale — purchases are refused",
	"（已下架）":        " (off sale)",
	"（不存在）":        " (missing)",
	"尚未配置任何 App Store 商品映射": "No App Store product mappings configured yet",
	"新增映射": "Add mapping",

	// The global new-purchase gate. The English has to carry BOTH halves of what
	// the switch does, because an operator reaching for it during an incident
	// will read exactly one sentence: it stops already-shipped builds selling,
	// and it does not touch anything already paid for.
	"App Store 新购买总闸": "App Store new-purchase gate",
	"紧急停售开关：关掉之后，所有已发布的 App 版本都无法再发起新的 App Store 购买。它不改动任何商品映射，重新打开即恢复原样。它不会影响已经付过钱的交易上报、恢复购买、自动续订与已生效的权益。": "Emergency stop-selling switch: once paused, no already-shipped build of the app can start a new App Store purchase. It changes no product mapping — resuming restores exactly what was there. It does NOT affect anything already paid for: transaction submission, restore purchases, renewals and existing entitlements all continue.",
	"总闸状态读取失败，请查看服务端日志；读取恢复前不提供开关（这不等于「已暂停」）":                                                               "Could not read the gate's state — check the server log. This is NOT the same as \"paused\". No control is offered until the read works: nobody can be asked to confirm a change away from a state nobody could determine.",
	"购买开放中":  "Purchases open",
	"新购买已暂停": "New purchases paused",
	"暂停新购买":  "Pause new purchases",
	"恢复新购买":  "Resume new purchases",

	// A-M3: shown instead of a fleet node's delete button while rows still block it.
	"条记录待清理（含已过期未回收的文件与上传会话），归零后才能删除": "record(s) left to clear (expired, not-yet-collected files and upload sessions count too); delete becomes available at zero",
	"无法读取剩余记录数，暂不提供删除":                "Could not read what is left on this node, so delete is not offered",

	// N-0930-7: retired (deleted, still being cleaned up) nodes.
	"已删除、等待清理的节点": "Deleted nodes still being cleaned up",
	"节点数：":        "Nodes:",
	"排队删除":        "Queued deletes",
	"删除时间(UTC)":   "Deleted (UTC)",
	"上传会话":        "Upload sessions",
	"文件记录":        "File records",
	"官方节点":        "Official node",
	"这些节点已被删除，不再参与放置、ICE、直连下载或滚动更新；保留它们只是为了让 GC 还能连到机器上删完残留的密文。下面的引用全部清零后，这一行会被自动移除。": "These nodes have been deleted and take no part in placement, ICE, direct downloads or rollouts; they are kept only so GC can still reach the machine to delete the remaining ciphertext. Each row is removed automatically once all of its references below reach zero.",
}

// adminLangCookie holds an explicit choice made in the console's header.
const adminLangCookie = "relayium_admin_lang"

// adminLangFrom picks the console language for one request.
//
// An explicit choice wins over the header, and that ordering is the whole point
// of the cookie existing. Accept-Language alone was not enough in practice: a
// great many browsers send en-US first regardless of who is holding them, so
// Chinese operators were handed an English console by a preference they never
// expressed. A header is a guess; the picker is an answer.
//
// The header remains the default for anyone who has not chosen, and no choice
// plus no English preference still means Chinese — what the console rendered
// before any of this existed.
func adminLangFrom(r *http.Request) string {
	if c, err := r.Cookie(adminLangCookie); err == nil {
		switch c.Value {
		case "zh", "en":
			return c.Value
		}
	}
	for _, part := range strings.Split(r.Header.Get("Accept-Language"), ",") {
		tag := strings.ToLower(strings.TrimSpace(strings.SplitN(part, ";", 2)[0]))
		switch {
		case tag == "zh" || strings.HasPrefix(tag, "zh-"):
			return "zh"
		case tag == "en" || strings.HasPrefix(tag, "en-"):
			return "en"
		}
	}
	return "zh"
}

// adminT is the `t` template function: {{t $.Lang "中文"}}.
func adminT(lang, zh string) string {
	if lang != "en" {
		return zh
	}
	if s, ok := adminEN[zh]; ok {
		return s
	}
	return zh
}

// handleAdminLang records an explicit language choice and returns the operator
// to the page they were on.
//
// POST rather than a link, so it goes through CSRFGuard like every other state
// change in the console. The redirect target is taken from the Referer but only
// ever used as a PATH under /admin: echoing a full URL back into a redirect is
// how an open redirect gets built by accident, and an admin console is the last
// place to hand someone a same-origin-looking hop to elsewhere.
func (s *Service) handleAdminLang(w http.ResponseWriter, r *http.Request) {
	lang := r.FormValue("l")
	if lang != "zh" && lang != "en" {
		lang = "zh"
	}
	http.SetCookie(w, &http.Cookie{
		Name: adminLangCookie, Value: lang, Path: s.AdminPath(),
		MaxAge: 365 * 24 * 3600, HttpOnly: true,
		Secure: s.CookieSecure(), SameSite: http.SameSiteLaxMode,
	})
	http.Redirect(w, r, adminReturnPath(r.Referer(), s.AdminPath()), http.StatusFound)
}

// adminReturnPath reduces a Referer to a path inside the console, or /admin.
func adminReturnPath(referer string, paths ...string) string {
	base := optionalAdminPath(paths)
	if referer == "" {
		return base
	}
	u, err := url.Parse(referer)
	if err != nil {
		return base
	}
	// Path only: the host is discarded rather than compared, so there is nothing
	// to get wrong about which hosts count as ours.
	p := u.EscapedPath()
	if p != u.Path || path.Clean(p) != p || strings.Contains(p, "//") || (p != base && !strings.HasPrefix(p, base+"/")) {
		return base
	}
	if u.RawQuery != "" {
		return p + "?" + u.RawQuery
	}
	return p
}
