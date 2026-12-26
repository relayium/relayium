"""Local search report. No query strings, identifiers, raw queries or URLs in output."""
import argparse
import csv
import datetime as dt
import html
import io
import json
import os
from pathlib import Path
import re
import unicodedata
from xml.etree import ElementTree
from urllib.parse import quote
import urllib.request

FIELDS = {
    "impressions": "Google 展示",
    "clicks": "Google 点击",
    "visible_impressions": "可见查询展示",
    "generic_impressions": "非品牌词展示",
    "generic_clicks": "非品牌词点击",
    "bing_clicks": "Bing 点击",
    "ai_citations": "Bing AI 引用",
    "chatgpt": "ChatGPT 引荐访问",
    "perplexity": "Perplexity 引荐访问",
    "search_visits": "搜索访问",
    "first_transfer": "首次传输完成",
    "signup": "注册",
    "downloads": "客户端下载",
    "indexed": "已编入索引",
    "submitted": "提交网址",
}
BRAND = re.compile(r"relay[\s._-]*ium", re.I)
RATES = [("可见查询展示覆盖率","visible_impressions","impressions"),
         ("点击率","clicks","impressions"), ("非品牌点击率","generic_clicks","generic_impressions"),
         ("收录率","indexed","submitted"), ("首次传输完成率","first_transfer","search_visits"),
         ("注册转化率","signup","search_visits")]
def count(value):
    if not re.fullmatch(r"[0-9]+", str(value)):
        raise ValueError("Expected nonnegative whole counts")
    return int(value)

def date(value):
    return dt.date.fromisoformat(value).isoformat()

def aggregate(stream):
    # One row per period. Blank is unknown and must not turn into zero.
    reader = csv.DictReader(stream)
    if not reader.fieldnames or len(set(reader.fieldnames)) != len(reader.fieldnames) or "period" not in reader.fieldnames or set(reader.fieldnames)-{"period",*FIELDS}:
        raise ValueError("Only the documented aggregate columns are accepted")
    output={}
    for row in reader:
        key=date(row.pop("period"))
        if key in output or None in row:
            raise ValueError("Duplicate period or extra data")
        output[key]={k:count(v) for k,v in row.items() if v not in (None,"")}
    return output

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args):
        return None

def google(start,end):
    # Fixed public property. Read only Search Analytics, never URL Inspection or indexing requests.
    site=quote("sc-domain:relayium.com",safe="")
    endpoint=f"https://www.googleapis.com/webmasters/v3/sites/{site}/searchAnalytics/query"
    token=os.environ.get("GSC_READ_TOKEN")
    if not token:
        raise ValueError("GSC_READ_TOKEN missing. Use a read-only token or aggregate CSV.")
    def query(dimensions):
        offset=0
        while True:
            params={"startDate":start,"endDate":end,"type":"web","dimensions":dimensions,
                    "dataState":"final","rowLimit":25000,"startRow":offset}
            req=urllib.request.Request(endpoint,data=json.dumps(params).encode(),headers={
                "Content-Type":"application/json","Authorization":"Bearer "+token})
            with urllib.request.build_opener(NoRedirect()).open(req, timeout=30) as res:
                rows=json.load(res).get("rows",[])
            yield from rows
            if len(rows)<25000:
                break
            offset+=len(rows)
    return summarize(query([]),query(["query"]))

def summarize(totals,keywords):
    result={}
    for row in totals:
        for f in ("clicks","impressions"):
            result[f]=int(row[f])
    weighted=0
    for row in keywords:
        result["visible_impressions"] = result.get("visible_impressions", 0) + int(row["impressions"])
        result.setdefault("generic_clicks", 0)
        result.setdefault("generic_impressions", 0)
        if BRAND.search(unicodedata.normalize("NFKC", row["keys"][0])):
            continue
        for f in ("clicks","impressions"):
            key="generic_"+f
            result[key]=result.get(key,0)+int(row[f])
        weighted+=row["position"]*row["impressions"]
    if result.get("generic_impressions"):
        result["position"]=round(weighted/result["generic_impressions"],2)
    return result

def inventory(root):
    sitemap=ElementTree.parse(root / "sitemap.xml")
    counts={"English":0,"简体中文":0,"历史翻译":0}
    for loc in sitemap.iter("{http://www.sitemaps.org/schemas/sitemap/0.9}loc"):
        url=loc.text.removeprefix("https://relayium.com/")
        key="简体中文" if url.startswith("zh/") else ("历史翻译" if re.match(r"(de|pt|es|fr|ar|ko|ja)/",url) else "English")
        counts[key]+=1
    return counts

def render(rows,site=None):
    periods=sorted(rows,reverse=True)
    columns=periods or ["暂无数据"]
    def metric(m,k):
        if k in m:
            return format(m[k],",")
        return "—"
    def ratio(m,n,d):
        return f"{m[n]/m[d]:.2%}" if n in m and m.get(d) else "—"
    def tr(label,cells):
        return '<tr><th scope="row">'+label+'</th>'+''.join("<td>"+c+"</td>" for c in cells)+'</tr>'
    data=[rows.get(col,{}) for col in columns]
    body=''.join(tr(name,[metric(m,key) for m in data]) for key,name in FIELDS.items())
    body+=tr("非品牌词加权平均排名",[metric(m,"position") for m in data])
    body+=''.join(tr(label,[ratio(m,n,d) for m in data]) for label,n,d in RATES)
    heading=''.join('<th scope="col">'+html.escape(k)+'</th>' for k in columns)
    cards=""
    if site:
        cards='<section>'+''.join(f"<article>{html.escape(k)}<strong>{v:,}</strong></article>" for k,v in {"站点地图页面":sum(site.values()),**site}.items())+"</section>"
    return """<!doctype html><html lang="zh-Hans"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline'">
<title>Relayium · 搜索与 AI 引用</title>
<style>body{font:16px/1.55 system-ui;margin:auto;padding:4vw;max-width:1120px;background:#f6f6fb;color:#242737}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(135px,1fr));gap:14px}
article{padding:1.1rem;border:1px solid #dddfea;background:white;border-radius:14px}
strong{display:block;font-size:1.7rem;color:#5036bd}
h1{font-size:clamp(24px,4vw,38px)}p{color:#50566c}div{overflow:auto;border-radius:14px}
table{width:100%;background:white;border-collapse:collapse;font-variant-numeric:tabular-nums}
th,td{text-align:right;padding:.6rem 1rem;white-space:nowrap;border-bottom:1px solid #ececf5}
th:first-child{text-align:left}thead{background:#5036bd;color:#fff}tbody tr:hover{background:#eeeaff}</style>
<main><p>Relayium / 仅供内部分析</p><h1>搜索与 AI 引用</h1>
"""+cards+"""<p>页面数来自本地构建，不能用作搜索收录数。按统计周期的起始日排列。破折号表示缺少数据或分母为零。引用次数不代表访问量。</p>
<div tabindex="0" role="region" aria-label="指标表"><table><thead><tr><th>指标</th>"""+heading+"""</tr></thead>
<tbody>"""+body+"""</tbody></table></div>
<p>可见查询展示覆盖率为查询明细展示量除以总展示量。匿名查询和数据截断会影响覆盖率。非品牌词仅依据可见明细估算，剔除包含 Relayium 及其大小写、全角、空格、点号、下划线和连字符变体的查询。仅比较同一时长、相同归因口径的周期。</p></main></html>"""

if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("--dist",type=Path)
    p.add_argument("--csv",type=Path)
    p.add_argument("--google",nargs=2,type=date,metavar=("START","END"))
    p.add_argument("--out",type=Path,required=True)
    a=p.parse_args()
    if a.out.resolve().is_relative_to(Path(__file__).resolve().parents[2]):
        p.error("Save reports outside the repository")
    records=aggregate(io.StringIO(a.csv.read_text(encoding="utf-8-sig"))) if a.csv else {}
    if a.google:
        start,end=a.google
        if end<start:
            p.error("End precedes start")
        fresh=google(start,end)
        if not fresh:
            p.error("No Google data for this period")
        period = records.setdefault(start,{})
        for field in ("impressions", "clicks", "visible_impressions", "generic_impressions", "generic_clicks"):
            period.pop(field, None)
        period.update(fresh)
    with a.out.open("x",encoding="utf-8") as f:
        f.write(render(records, inventory(a.dist) if a.dist else None))
