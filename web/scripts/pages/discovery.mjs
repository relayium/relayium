import { appShell } from "./page-shell.mjs";
import { pageStyle, THEME_HEAD } from "./page-chrome.mjs";
import {
  esc,
  pageTitle,
  absUrl,
  urlPath,
  BCP47,
  ctaHref,
  OG_IMAGE,
  OG_IMAGE_META,
  OG_LOCALE,
} from "./shared.mjs";
import { topics, checked } from "./content/discovery.mjs";
import { sources, alternatives } from "./content/sources.mjs";
import plans from "./content/plan-snapshot.json" with { type: "json" };
import times from "./content/benchmarks.json" with { type: "json" };

const paired = {
  ...topics,
  "compare/alternatives": [
    ["File transfer alternatives by task", "文件互传工具怎么选"],
    [
      "Choose by what the receiver can do. Compare nearby sharing, encrypted links and continuous sync. Product names lead to their official documentation.",
      "按接收方的条件选择就近分享、加密链接或持续同步。点击产品名称查看官方说明。",
    ],
  ],
};
const chinese = {
  pricing: [
    "Relayium 价格与免费额度",
    "同网实时直传免费，托管服务按套餐提供流量、存储和保留期限。下表列出官网美元价格。年费是全年总价。",
    "如何读懂额度",
    "存储指当前占用量。每月流量包括托管上传、下载和计入额度的中继流量。用掉额度不会产生按次扣款。上传还受滚动每日限额约束，操作前请看账户提示。",
    "如何选择",
    "偶尔在同一网络传文件，无需注册。异地创建配对码需要登录，加入者不需要账号。对方稍后领取时，先比较文件大小、收件人数和保留时间。",
  ],
  cli: [
    "Relayium CLI 命令行文件传输",
    "在 Linux、macOS 和 Windows 之间传文件、生成加密下载链接，或使用现有 SSH 连接同步目录。",
    "先试一个小文件",
    "从应用页选择适合系统的版本。运行 relayium --version 核对版本，运行 relayium login 并在浏览器授权。用不含私人数据的测试文件试传，确认接收成功再处理大目录。",
    "对方稍后下载",
    "发送端运行 relayium up ./report.pdf，私下发送包含 #k= 片段的完整链接。接收端用浏览器打开，或将完整链接作为带引号的参数传给 relayium down。试下载也可能消耗下载次数。",
    "两台服务器之间",
    "已配置 SSH 时，先核对主机和目录，再按备份指南预览。需要一直接收时，安装设备收件箱服务，避免关闭终端后任务中断。",
  ],
  "device-inbox": [
    "我的设备与设备收件箱",
    "从浏览器给自己的手机、电脑、NAS 或服务器发文件。目标设备离线时可以排队。只有设备确认写入后，才显示已保存。",
    "第一次投递",
    "在接收设备安装应用或命令行，登录同一账号并启用接收。电脑可选择接收目录。打开浏览器的“我的设备”，核对目标名称，先发送一个小文件。",
    "文件在哪里？",
    "Mac 请检查所选目录。iPhone 或 iPad 请打开“文件”，在本机的 Relayium 文件夹中找 Received。安卓需要保持应用打开。等待投递时可检查接收开关、磁盘和确认请求。",
    "与即时传输有什么区别？",
    "支持的客户端还可接收来自自己其他设备的消息并保留本机历史。浏览器实时临时文本需要双方同时在线。发给其他账号的朋友时，改用配对码或加密下载链接。",
  ],
};

const style = pageStyle(`
.discovery{line-height:1.7;overflow-wrap:anywhere}
.discovery h1{font-size:clamp(1.65rem,4vw,2.35rem);line-height:1.19;text-wrap:balance}
.discovery h2{font-size:1.1rem;line-height:1.4}
.discovery .lead{font-size:1.05rem;color:var(--text-h)}
.discovery .scroll{overflow-x:auto;border:1px solid var(--border);border-radius:var(--radius);margin-block:20px}
.discovery table{border-collapse:collapse;width:100%;font-size:.9rem;background:var(--card);font-variant-numeric:tabular-nums}
.discovery th,.discovery td{text-align:start;vertical-align:top;padding:12px;min-width:7.2em;border-bottom:1px solid var(--border)}
.discovery th{color:var(--text-h);background:var(--bg)}
.discovery a:hover{text-decoration-thickness:2px}
.discovery :focus-visible{outline:2px solid var(--accent-fg);outline-offset:2px}
.discovery .read{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,15rem),1fr));gap:8px}
.discovery .read a{display:block;background:var(--card);border:1px solid var(--border);border-radius:var(--radius);padding:14px;text-decoration:none}
.discovery .read a:hover{border-color:var(--accent-fg)}
`);
const anchor = (url, title) => `<a href="${esc(url)}">${esc(title)}</a>`;
const language = (lang) => (en, zh) => (lang === "zh" ? zh : en);
const resources = [
  ["about", "About", "关于"],
  ["transfer-modes", "Transfer modes", "传输方式"],
  ["guides", "Guides", "使用指南"],
  ["how-to", "How-to", "操作指南"],
  ["compare", "Comparisons", "产品对比"],
  ["benchmarks", "Benchmarks", "性能实测"],
  ["faq", "FAQ", "常见问题"],
  ["support", "Support", "支持"],
  ["security", "Security", "安全说明"],
  ["privacy", "Privacy", "隐私政策"],
];
export function resourceNav(lang) {
  const t = language(lang);
  return `<nav aria-label="${t("Resources", "资料")}"><p>${resources.map(([slug, en, zh]) => anchor(urlPath(slug, lang), t(en, zh))).join(" · ")}</p></nav>`;
}
function table(label, head, rows) {
  const cells = (row, header) =>
    row
      .map((value, i) => {
        const tag = header || !i ? "th" : "td";
        const scope = header ? ' scope="col"' : i ? "" : ' scope="row"';
        return `<${tag}${scope}>${value}</${tag}>`;
      })
      .join("");
  return `<div class="scroll" tabindex="0" role="region" aria-label="${esc(label)}"><table><thead><tr>${cells(head, true)}</tr></thead><tbody>${rows.map((row) => `<tr>${cells(row, false)}</tr>`).join("")}</tbody></table></div>`;
}
export function planTable(lang) {
  const t = language(lang);
  const size = (n) =>
    n < 2 ** 30 ? n / 2 ** 20 + " MiB" : n / 2 ** 30 + " GiB";
  const price = (n, enabled) =>
    n === 0 ? "$0" : enabled ? "$" + (n / 100).toFixed(2) : "—";
  return (
    table(
      t("Website plans", "官网套餐"),
      t(
        [
          "Plan",
          "USD / month",
          "USD / year",
          "Storage",
          "Traffic / month",
          "Retention (days)",
        ],
        [
          "方案",
          "月费（美元）",
          "年费（美元）",
          "存储",
          "每月流量",
          "最长保留（天）",
        ],
      ),
      plans.map((p) => [
        esc(p.name),
        price(p.priceMonthly, p.purchasableMonthly),
        price(p.priceYearly, p.purchasableYearly),
        size(p.storageBytes),
        size(p.trafficBytes),
        p.retentionSecs / 86400,
      ]),
    ) +
    `<p>${t("Relayium.com rates checked", "Relayium.com 网页端价格核对日期")} ${checked}. ${anchor("/pricing?lang=" + lang, t("Check current plans before subscribing", "订阅前查看当前方案"))}</p>`
  );
}
function matrix(lang) {
  const t = language(lang);
  return (
    table(
      t("Modes", "传输模式"),
      t(
        ["Browser action", "Online together?", "Sign-in", "Hosted ciphertext?"],
        ["网页操作", "双方同时在线", "登录要求", "服务端暂存密文"],
      ),
      [
        [
          anchor(ctaHref(lang), t("Same network", "同网直传")),
          t("Yes", "是"),
          t("Neither", "均无需"),
          t("No", "否"),
        ],
        [
          anchor(urlPath("cross-network", lang), t("Pairing code", "跨网配对")),
          t("Yes", "是"),
          t("Creator only", "创建者"),
          t("Relay only", "仅中继，不存储"),
        ],
        [
          anchor(
            urlPath("offline-transfer", lang),
            t("Download link", "下载链接"),
          ),
          t("No", "否"),
          t("Sender only", "发送者"),
          t("Until expiry or deletion", "过期或删除前"),
        ],
        [
          anchor(urlPath("device-inbox", lang), t("My Devices", "我的设备")),
          t("No", "否"),
          t("Same account", "同一账号"),
          t("Queued for receiver", "等待接收"),
        ],
      ],
    ) +
    `<p>${t("All four paths use end-to-end encryption. The first three work in browsers. My Devices needs an enrolled app or CLI receiver.", "四种方式均采用端到端加密。前三种可在浏览器中完成。“我的设备”需要已登记的应用或命令行接收端。")}</p>`
  );
}
function benchmark(lang) {
  const t = language(lang);
  const median = (a) =>
    [...a].sort((a, b) => a - b)[Math.floor(a.length / 2)].toFixed(1);
  const names = {
    text: t("Text", "文本"),
    small: "10 KiB",
    large: "8 MiB",
    batch: "100 × 10 KiB",
    batch500: "500 × 10 KiB",
    small1000: "1,000 × 1 KiB",
    concat1000: "1,000 KiB",
  };
  return (
    table(
      t("Median time", "中位耗时"),
      [
        t("Payload", "负载"),
        t("Trials per direction", "每方向次数"),
        "A → B (ms)",
        "B → A (ms)",
      ],
      Object.entries(names).map(([key, name]) => [
        name,
        times[key + "/A→B"].length,
        ...["A→B", "B→A"].map((d) => median(times[key + "/" + d])),
      ]),
    ) +
    `<p>${t("Median milliseconds from file selection or text send to verified receipt. Many tiny files took longer than one file of the same total size. If you only need a single download, consider making an archive first.", "从选择文件或发送文字，到接收端校验完成的中位毫秒数。相同总容量下，很多小文件比单文件耗时更长。若只需一次下载，可以先打包。")}</p>
    <h2>${t("How we measured", "测试方法")}</h2>
    <p>Apple M4 Pro · Chrome 159 · WebRTC loopback · 2026-12-25. ${t("Two browser contexts on one Mac, simulated signaling, in-memory receiver, one warm-up excluded. Includes SHA-256 verification. No WAN, TURN, physical disk, native client or Wi-Fi measurements. These small samples do not predict real-world speed.", "同一台 Mac 的两个浏览器上下文，模拟信令，内存接收，排除一次预热，包含 SHA-256 校验。未测公网、中继、物理磁盘、原生应用或 Wi-Fi。小样本不能预测实际传输速度。")}</p>
    <p>${anchor("https://github.com/relayium/relayium/blob/13f6d6cca3762e86fa62265698dcd2bcb4a4af54/web/e2e/transfer-performance.mjs", t("Test code at 13f6d6cca", "测试代码 13f6d6cca"))}</p>
    <pre tabindex="0"><code>cd web
npm ci
npm run build
npm run bench:transfer -- --samples 5 --out standard.json
npm run bench:transfer -- --samples 3 --case small-files --out batch.json
# batch500 · 17cd4a0f6
npm run bench:transfer -- --samples 3 --case batch500 --out batch500.json</code></pre>`
  );
}

const extra = {
  "transfer-modes": matrix,
  pricing: planTable,
  benchmarks: benchmark,
  "compare/alternatives": (lang) =>
    table(
      language(lang)("Choices", "选择依据"),
      language(lang)(
        ["Tool and source", "Consider it for", "Relayium option"],
        ["产品和来源", "适用场景", "Relayium 的选择"],
      ),
      alternatives.map(([label, url, en, zh, a, b]) => [
        anchor(url, label),
        language(lang)(en, zh),
        language(lang)(a, b),
      ]),
    ),
};
export function reading(lang) {
  const t = language(lang);
  return Object.entries(paired)
    .map(([slug, words]) => anchor(urlPath(slug, lang), t(...words[0])))
    .join(" · ");
}
const guides = [
  "device-inbox-server",
  "back-up-a-server-over-ssh",
  "server-to-server-transfers",
  "sync-a-large-folder-between-servers",
  "automate-server-backups",
  "self-host-relayium",
];
function render(slug, lang, words) {
  const [title, description, ...sections] = words;
  const t = language(lang);
  const canonical = absUrl(urlPath(slug, lang));
  const link = (s, name) => anchor(urlPath(s, lang), name);
  const labels = t(
    [
      "Set up a Linux receiver",
      "SSH backup",
      "Between servers",
      "Sync folders",
      "Automate backups",
      "Self-hosting",
    ],
    [
      "Linux 接收服务",
      "SSH 备份",
      "服务器互传",
      "目录同步",
      "自动备份",
      "自行部署",
    ],
  );
  const links = ["guides/remote-nas", "how-to/iphone-linux", "cli", "device-inbox"].includes(slug)
    ? guides.map((s, i) =>
        link(
          (s === "automate-server-backups" ? "how-to/" : "guides/") + s,
          labels[i],
        ),
      )
    : [
        link("apps", t("Get the apps", "获取应用")),
        link("transfer-modes", t("Choose a transfer mode", "选择传输方式")),
        link("large-file-transfer", t("Plan a large transfer", "大文件传输")),
        link("compare/alternatives", t("Compare other tools", "比较其他工具")),
      ];
  if (slug === "large-file-transfer") {
    links.splice(2, 1, link("how-to/send-large-files-without-cloud", t("Live transfer steps", "实时传输步骤")),
      link("pricing", t("Check allowances", "查看额度")), link("benchmarks", t("Measured examples", "查看实测")));
  }
  if (slug === "faq")
    links.push(
      link("pricing", t("Plan limits", "套餐额度")),
      link("device-inbox", t("Check delivery", "查看投递状态")),
    );
  const action = Object.hasOwn(chinese, slug)
    ? "/" + slug + "?lang=zh"
    : ctaHref(lang);
  const content = `<main class="discovery">
    <p class="crumbs">${link("guides", t("Guides", "使用指南"))} / <time datetime="${checked}">${checked}</time></p>
    <h1>${esc(title)}</h1><p class="lead">${esc(description)}</p>
${extra[slug]?.(lang) ?? ""}
${sections.map((s, i) => (i % 2 === 0 ? `<section class="sheet"><h2>${esc(s)}</h2>` : `<p>${esc(s)}</p></section>`)).join("")}
    <p>${anchor(action, t("Open Relayium", { pricing: "打开实时定价页", cli: "打开命令行工具页", "device-inbox": "进入我的设备" }[slug] ?? "打开 Relayium"))} · ${anchor("https://github.com/relayium/relayium", t("Source code", "源代码"))}</p>
    <h2>${t("Next steps", "继续了解")}</h2><div class="read">${links.join("")}</div>
  </main>${resourceNav(lang)}`;
  const foot = linkSwitch(slug);
  const schema =
    slug === "faq"
      ? {
          "@type": "FAQPage",
          mainEntity: sections.flatMap((s, i) =>
            i % 2
              ? []
              : [
                  {
                    "@type": "Question",
                    name: s,
                    acceptedAnswer: {
                      "@type": "Answer",
                      text: sections[i + 1],
                    },
                  },
                ],
          ),
        }
      : { "@type": "WebPage" };
  const meta = JSON.stringify({
    "@context": "https://schema.org",
    ...schema,
    name: title,
    description,
    url: canonical,
    inLanguage: BCP47[lang],
    dateModified: checked,
    publisher: { "@type": "Organization", "@id": absUrl("/#org"), name: "Relayium", url: absUrl("/") },
  }).replace(/</g, "\\u003c");
  return `<!doctype html>
<html lang="${BCP47[lang]}"><head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <title>${esc(pageTitle(title))}</title>
    <meta name="description" content="${esc(description)}" />
    <meta name="robots" content="index, follow" />
    <link rel="canonical" href="${canonical}" />
    ${["en", "zh", "x-default"].map((k) => `<link rel="alternate" hreflang="${BCP47[k] ?? k}" href="${absUrl(urlPath(slug, k === "zh" ? "zh" : "en"))}" />`).join("\n    ")}
    <link rel="icon" type="image/svg+xml" href="/favicon.svg" />
    ${THEME_HEAD}
    <meta property="og:type" content="website" />
    <meta property="og:title" content="${esc(title)}" />
    <meta property="og:description" content="${esc(description)}" />
    <meta property="og:url" content="${canonical}" />
    <meta property="og:site_name" content="Relayium" />
    <meta property="og:locale" content="${OG_LOCALE[lang]}" />
    <meta property="og:image" content="${OG_IMAGE}" />
    ${OG_IMAGE_META}
    <meta name="twitter:card" content="summary_large_image" />
    <meta name="twitter:title" content="${esc(title)}" />
    <meta name="twitter:description" content="${esc(description)}" />
    <meta name="twitter:image" content="${OG_IMAGE}" />
    <script type="application/ld+json">${meta}</script>
    <style>${style}</style>
  </head><body>${appShell({ lang, home: ctaHref(lang), content, foot })}</body></html>`;
}
function linkSwitch(slug) {
  return `<nav class="langbar">${anchor(urlPath(slug, "en"), "English")} · ${anchor(urlPath(slug, "zh"), "中文")}</nav>`;
}
export function discoveryPages() {
  return [
    ...Object.entries(paired).flatMap(([slug, copy]) =>
      ["en", "zh"].map((lang) => ({
        url: urlPath(slug, lang),
        html: render(
          slug,
          lang,
          copy.map((pair) => language(lang)(...pair)),
        ),
      })),
    ),
    ...Object.entries(chinese).map(([slug, copy]) => ({
      url: urlPath(slug, "zh"),
      html: render(slug, "zh", copy),
    })),
  ];
}
export function supplement(page) {
  const match = page.path.match(
    /^(zh\/)?(compare|guides|how-to)\/(?:([^/]+)\/)?index\.html$/,
  );
  if (!match) return page;
  const [, prefix, group, key] = match;
  const lang = prefix ? "zh" : "en",
    t = language(lang);
  let add = !key && group !== "guides" ? "" : resourceNav(lang);
  if (!key && group === "compare")
    add = anchor(
      urlPath("compare/alternatives", lang),
      t("Choose an alternative by task", "按场景选择替代工具"),
    );
  if (!key && group === "how-to")
    add = ["iphone-windows", "android-mac", "iphone-linux"]
      .map((k) => {
        const slug = "how-to/" + k;
        return anchor(urlPath(slug, lang), t(...paired[slug][0]));
      })
      .join(" · ");
  if (!key && group === "guides")
    add =
      `<h2>${t("More ways to transfer", "更多传输场景")}</h2><p>${reading(lang)}</p>` +
      add;
  if (key && group === "compare") {
    if (!sources[key]) throw Error("Missing product source for " + key);
    add =
      `<aside><p>${anchor(sources[key], t("Official product reference", "产品官方资料"))}${key === "wetransfer" ? " · " + anchor("https://wetransfer.com/help-center/subscriptions/plan-limits",t("Plan limits","套餐限制")) + " · " + anchor("https://wetransfer.com/help-center/enterprise/end-to-end-encryption",t("Enterprise encryption","企业加密")) : key === "snapdrop" ? " · " + anchor("https://github.com/schlagmichdoch/PairDrop","PairDrop") : ""} · ${checked} · ${anchor(urlPath("compare/alternatives", lang), t("Other alternatives", "其他替代工具"))}</p></aside>` +
      add;
  }
  return { ...page, html: page.html.replace("</main>", add + "</main>") };
}

// Keep the editorial fallback in the source template for unbuilt development.
// Ship normal HTML for the seven public entry points. Private shells stay untouched.
export function staticOverview(html, file) {
  if (html.includes('content="noindex')) return html;
  const block =
    /<!-- SEO-BODY -->\s*<noscript>\s*<main>([\s\S]*?)<\/main>\s*<\/noscript>\s*<!-- \/SEO-BODY -->/;
  if (!block.test(html))
    throw Error("Missing static route content for " + file);
  return html.replace(block, (_, body) => {
    if (file === "pricing.html")
      body = body.replace("</h1>", "</h1>" + planTable("en"));
    return (
      '<main class="discovery" id="public-overview">' +
      body +
      resourceNav("en") +
      "</main>"
    );
  });
}
