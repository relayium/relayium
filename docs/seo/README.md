# 公开内容与搜索质量检查

## 发布前

使用项目指定的 Node 版本和本机 Chrome。在产品仓库根目录执行，构建会刷新受版本控制的公开页面。提交前核对生成差异。

```sh
cd web
npm ci
npm run build
npm run check:discovery
npm run check:discovery -- --live-plans
npm run test:discovery
cd ..
node --test scripts/test/llms-text-test.mjs scripts/test/readme-product-facts-test.mjs scripts/test/public-sas-copy-test.mjs
python3 -B scripts/seo/test_report.py
```

离线检查站点地图、静态文本、页面间链接、中英文互链和私有页面排除。联网检查单独对照公开的 `/api/plans` 与 `/api/config` 的上传上限。网络中断时重试，不能把中断当作价格一致。网站 CI 在构建后自动执行离线检查和浏览器检查，后者用本地套餐数据，在手机及桌面宽度下检查挂载、标题、摘要、规范网址及语言链接。

## 发布后

在与已发布版本一致的产品仓库内，使用发布时的 web/dist。运行下面的只读检查。

```sh
cd web
npm run check:discovery -- --live-plans --live-site
```

这会请求 relayium.com 的公开地址。检查 8 条旧地址带普通语言参数一次跳转，核对 sitemap、robots、两份 AI 文本、三份客户端更新文件，并比较 16 个中英文入口的原始 HTML 与本地构建。检查返回内容、页面索引指令和规范网址。结果不代表第三方已收录。若官网版本与本地不同，先查部署版本和 CDN 缓存，再核对页面生成输入。不要用待发布目录判断旧版线上故障。

### 信息维护

- 每次套餐变更时，对照公开接口更新 `web/scripts/pages/content/plan-snapshot.json` 中已有字段。仅保留 ID、名称、月价和年价（美分）、存储和流量（字节）、保留期（秒）及两个购买开关。核对静态页面、动态购买页和两份 AI 文本。快照只用于公开说明与测试，购买仍走原有服务。
- 中英文场景、模式矩阵、FAQ 和事实页共用 `web/scripts/pages/discovery.mjs` 与 `content/discovery.mjs`。先写清谁登录、双方是否需在线、传输路径和限制，再链接操作页。发布前按 `content/sources.mjs` 中的官方来源逐项复核竞品。确认后再更新核对日期。对旧语言页只做事实勘误，按路径和语言查看收录、点击与外部链接后再决定是否合并。
- `web/public/llms.txt` 提供摘要，`llms-full.txt` 保留细节。套餐、有效期、CLI 版本和隐私边界变动时两份都要核对。搜索与训练用途可分别管理。切换爬虫策略时同步审查所有分组的私有路径，保留页面 noindex 和应用鉴权。
- 基准原始样本的公开子集在 `content/benchmarks.json`。在 web 目录先执行 `bench_dir="$(mktemp -d)"`，再分别运行 `npm run bench:transfer -- --samples 5 --out "$bench_dir/default.json"`、`npm run bench:transfer -- --samples 3 --case batch500 --out "$bench_dir/batch500.json"` 和 `npm run bench:transfer -- --samples 3 --case small-files --out "$bench_dir/small-files.json"`。只发布核实的双向计时和测试条件。回环与内存接收结果无法预测广域网和真实磁盘的表现。
- 扩大实测时用两台独立设备、可校验的合成文件及足够磁盘，分别记录 1、10、50、100 GB 的完成率、耗时、峰值内存和目标文件校验。按系统、浏览器、Wi-Fi 5/6、有线或跨网中继分组，注明失败与不支持的组合。未经复测不写入产品承诺。

## 本地趋势看板

在仓库外生成独立 HTML，输出必须是新文件。Python 3.10 以上，无第三方依赖。未提供运营数据时只显示本地页面库存，空值用破折号表示。

```sh
report_dir="$(mktemp -d)"
python3 -B scripts/seo/report.py --dist web/dist --out "$report_dir/inventory.html"
```

可选 `--csv /path/to/aggregates.csv`。按等长周期填写一行，period 是起始日 YYYY-MM-DD，其余列可省略或留空，只接受非负整数。仅导入有权使用的汇总数，避免写入用户信息、查询词、下载地址或密钥。

```csv
period,impressions,clicks,visible_impressions,generic_impressions,generic_clicks,bing_clicks,ai_citations,chatgpt,perplexity,search_visits,first_transfer,signup,downloads,indexed,submitted
```

- 已有只读授权时，通过进程环境 `GSC_READ_TOKEN` 和 `--google YYYY-MM-DD YYYY-MM-DD` 读取 [Search Analytics](https://developers.google.com/webmaster-tools/v1/searchanalytics/query) 的 sc-domain:relayium.com 最终数据。起止日都计入。Google 数据覆盖同起始日的相应列，按可见查询排除品牌词并按展示量加权计算平均位置。可见查询展示覆盖率为明细展示量与总展示量之比。匿名查询与接口截断会影响覆盖率。品牌判断先做 NFKC 规范化，再匹配 Relayium，忽略大小写及 relay 和 ium 之间的空白、点、下划线和连字符。该规则不推断所有拼写错误。脚本只在内存里处理查询。没有可见明细时非品牌数据留空。
- Bing 点击和 AI 引用分别取自 Bing Webmaster Tools 的搜索和 AI 报告。ChatGPT 和 Perplexity 填引荐访问。收录数和提交数采用同一个站点地图范围。同一周期的搜索访问、首次传输完成和注册应使用相同归因范围，按完成目标的访问去重。下载量单列。没有可用来源就留空。脚本不会向应用加入跟踪代码。
- 上线时记录基线，按周复查收录、非品牌查询、被引用页面及实际访问，满 28 天后对照等长周期。优先检查展示多而点击少的页面、规范网址异常及引用中的旧事实。
