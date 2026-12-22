package main

import (
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/relayium/relayium/internal/cloud"
)

// UploadPolicy is present on success only. Null means the effective limit
// cannot be determined, never the same thing as false or zero.
type UploadPolicy struct {
	BurnAfterRead *bool  `json:"burnAfterRead"`
	MaxDownloads  *int64 `json:"maxDownloads"`
}

func resolvedPolicy(op cloud.UpOperation, result cloud.UploadResult) *UploadPolicy {
	var limit int64
	switch {
	case result.MaxDownloads != nil:
		limit = *result.MaxDownloads
		if limit < 0 {
			return &UploadPolicy{}
		}
	// Older servers don't return a limit. Their resolveRetention contract
	// still determines burn and TTL-only shares without a settings lookup.
	case op.Burn || op.MaxDownloads == 1:
		limit = 1
	case op.TTLSeconds > 0 && op.MaxDownloads == 0:
		limit = 0
	default:
		// A requested N>1 can be capped even to 1. Old journals may also
		// have left every choice to the deployment.
		return &UploadPolicy{}
	}
	burn := limit == 1
	return &UploadPolicy{BurnAfterRead: &burn, MaxDownloads: &limit}
}

func chineseMessages() bool {
	for _, key := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if v := os.Getenv(key); v != "" {
			locale, _, _ := strings.Cut(strings.ToLower(v), ".")
			locale = strings.ReplaceAll(locale, "_", "-")
			return locale == "zh" || locale == "zh-cn" || locale == "zh-sg" || strings.HasPrefix(locale, "zh-hans")
		}
	}
	return false
}

func (policy *UploadPolicy) print(w io.Writer, result cloud.UploadResult) {
	zh := chineseMessages()
	label := func(en, cn string) string {
		if zh {
			return cn
		}
		return en
	}
	unknown := label("not reported", "服务端未提供")
	expiry, burn, count := unknown, unknown, unknown
	if result.ExpiresAt > 0 {
		expiry = time.Unix(result.ExpiresAt, 0).UTC().Format(time.RFC3339)
		if result.TTLSeconds > 0 {
			duration := formatTTL(result.TTLSeconds)
			if result.TTLSeconds == secsPerDay {
				duration = label("24 hours", "24 小时")
			}
			expiry = duration + " (" + expiry + ")"
		} else if remaining := result.ExpiresAt - time.Now().Unix(); remaining >= secsPerDay-60 && remaining <= secsPerDay+60 {
			// Older servers only report an absolute time. Label the estimate
			// as remaining time, not the original duration of a recovered link.
			expiry = label("about 24 hours left", "约剩 24 小时") + " (" + expiry + ")"
		}
	}
	if policy.MaxDownloads != nil {
		burn = label("off", "关闭")
		if *policy.BurnAfterRead {
			burn = label("on", "开启")
		}
		count = label("unlimited", "不限")
		if *policy.MaxDownloads > 0 {
			count = strconv.FormatInt(*policy.MaxDownloads, 10)
		}
	}
	fmt.Fprintln(w, label("Upload successful", "上传成功"))
	fmt.Fprintln(w, label("Retention:", "有效期："), expiry)
	fmt.Fprintln(w, label("Burn after read:", "阅后即焚："), burn)
	fmt.Fprintln(w, label("Max downloads:", "最大下载次数："), count)
	if policy.BurnAfterRead != nil && *policy.BurnAfterRead {
		fmt.Fprintln(w, label("A verification download will invalidate this link.", "回下载校验会用掉唯一一次下载机会。"))
	}
	fmt.Fprintln(w, label("Open the link in a browser or pipe it to `relayium down -` (for example, pbpaste | relayium down -).", "可在浏览器中打开链接，也可以通过管道传给 `relayium down -`，例如 pbpaste | relayium down -。"))
}

func printUnavailableHint(w io.Writer) {
	if chineseMessages() {
		fmt.Fprintln(w, "请核对完整链接。文件可能已过期、被删除或已达下载上限。开启阅后即焚（--burn）时，回下载校验也会用掉唯一一次下载。请向发送者确认保留策略或索取新链接。")
		return
	}
	fmt.Fprintln(w, "Check the full link. It may have expired, been deleted or reached its download limit.")
	fmt.Fprintln(w, "With --burn, a verification download also consumes the link. Ask the sender to check the upload policy or share a new link.")
}
