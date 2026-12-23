package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"

	"github.com/relayium/relayium/internal/cloud"
)

type inspectDoc struct {
	Available        *bool `json:"available"`
	ManifestVerified bool  `json:"manifestVerified"`
	*cloud.Inspection
	Error string `json:"error,omitempty"`
}

func runInspect(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("inspect", flag.ContinueOnError)
	// The flag parser may echo an entire broken link or a value as a diagnostic.
	fs.SetOutput(io.Discard)
	server := fs.String("server", "", "override the cloud server")
	asJSON := fs.Bool("json", false, "print one JSON object")
	if wantsHelpFS(fs, args) {
		fmt.Fprint(stdout, inspectUsage)
		return 0
	}
	if err := parseArgs(fs, args); err != nil {
		if regexp.MustCompile(`^flag provided but not defined: -[a-z][a-z-]{0,30}$`).MatchString(err.Error()) {
			fmt.Fprintln(stderr, err)
		} else {
			fmt.Fprintln(stderr, "inspect: invalid flags, see relayium inspect -h")
		}
		return 2
	}
	zh := chineseMessages()
	label := func(en, cn string) string {
		if zh {
			return cn
		}
		return en
	}
	fail := func(code int, reason, msg string) int {
		if *asJSON {
			d := inspectDoc{Error: reason}
			if reason == "unavailable" {
				d.Available = new(bool)
			}
			if json.NewEncoder(stdout).Encode(d) != nil {
				return 1
			}
		} else {
			fmt.Fprintln(stderr, msg)
		}
		return code
	}
	invalid := func() int {
		return fail(2, "invalid_input", label("Check the full link, key and server. To read one link from a pipe, use relayium inspect -", "请核对完整链接、密钥和服务器地址。可通过管道将单个链接传给 relayium inspect -"))
	}
	if fs.NArg() != 1 {
		return invalid()
	}
	claim := fs.Arg(0)
	if claim == "-" {
		var err error
		claim, err = readClaimFromStdin(downStdin(), downStdinIsTerminal())
		if err != nil {
			return invalid()
		}
	}
	if len(claim) > maxStdinClaim || strings.ContainsAny(claim, "\r\n") || strings.Count(claim, "#") != 1 {
		return invalid()
	}
	origin, id, key, err := cloud.ParseClaim(claim)
	if err != nil {
		return invalid()
	}
	if *server == "/" {
		return invalid()
	}
	client := cloud.NewClient(strings.TrimSuffix(resolveDownServer(origin, *server), "/"))
	info, err := client.Inspect(context.Background(), id, key)
	switch {
	case errors.Is(err, cloud.ErrInvalidClaim):
		return invalid()
	case errors.Is(err, cloud.ErrLinkUnavailable):
		return fail(1, "unavailable", label("Link unavailable. Check the complete link with the sender. It may have expired, been deleted or reached its download limit.", "链接不可用。请向发送者核对完整链接，文件可能已过期、被删除或已达下载上限。"))
	case errors.Is(err, cloud.ErrUnverifiedManifest):
		return fail(1, "manifest_unverified", label("Cannot verify the file list. Check the key or request a new link.", "文件清单验证失败。请检查密钥或索取新链接。"))
	case err != nil:
		return fail(1, "metadata_error", label("Could not read link metadata. Check the server and try again.", "无法读取链接信息。请检查服务器地址并稍后重试。"))
	}
	if *asJSON {
		available := true
		if json.NewEncoder(stdout).Encode(inspectDoc{Available: &available, ManifestVerified: true, Inspection: info}) != nil {
			return 1
		}
		return 0
	}
	unknown := label("unknown", "未知")
	expiry, burn, limit := unknown, unknown, unknown
	if info.ExpiresAt != nil {
		expiry = time.Unix(*info.ExpiresAt, 0).UTC().Format(time.RFC3339)
	}
	if info.BurnAfterRead != nil {
		burn = label("off", "关闭")
		if *info.BurnAfterRead {
			burn = label("on", "开启")
			limit = "1"
		}
	}
	fmt.Fprintln(stdout, label("File list verified. File contents were not downloaded or checked.", "文件清单已验证，未下载或校验文件内容。"))
	fmt.Fprintf(stdout, label("Files: %d (%d bytes)\n", "文件数：%d（共 %d 字节）\n"), info.FileCount, info.TotalBytes)
	fmt.Fprintln(stdout, label("Expires at:", "到期时间："), expiry)
	fmt.Fprintln(stdout, label("Burn after read:", "阅后即焚："), burn)
	fmt.Fprintln(stdout, label("Max downloads:", "最大下载次数："), limit)
	if info.BurnAfterRead != nil && *info.BurnAfterRead {
		fmt.Fprintln(stdout, label("Downloading for verification would consume the only download.", "回下载校验会用掉唯一一次下载机会。"))
	}
	return 0
}
