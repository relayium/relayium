import type {Dashboard} from "./collection";

type Preferences={pinned?:boolean; folded?:boolean};
export function linkPreferences(owner:string):Record<string,Preferences>{
  try {
    const items=JSON.parse(localStorage.getItem("collect-display:"+owner)??"{}");
    if (items && typeof items==="object" && !Array.isArray(items)) return items;
  } catch { /* optional */ }
  return {};
}

// Only opaque identifiers and deadlines are persisted, never PINs or file names.
export function reminders(data:Dashboard, now:number, zh:boolean) {
  const key="collect-deadlines:"+data.owner;
  let prior:Record<string,number>={};
  try { prior=JSON.parse(localStorage.getItem(key)??"{}")||{}; } catch { /* optional */ }
  const next:Record<string,number>={}, messages=new Set<string>();
  for (const l of data.links) {
    if (l.state!=="open" && l.state!=="paused") continue;
    if (l.pinUntil) {
      const old=prior[l.id];
      if (old && old!==l.pinUntil && old<=now)
        messages.add(zh?"固定地址 PIN 已轮换，请重新分享。":"The permanent PIN rotated. Share the new code.");
      next[l.id]=l.pinUntil;
      if (l.pinUntil>now && l.pinUntil-now<=86400) messages.add(zh?"固定地址 PIN 将在一天内更换。":"The permanent PIN rotates within a day.");
    }
    if (!l.fixed && (l.usedCount>=0.8*l.submissions || l.usedBytes>=0.8*l.bytes))
      messages.add(zh?"有临时链接的额度已使用至少 80%。":"A temporary link has used at least 80% of its allowance.");
    if (!l.fixed && l.expires>now && l.expires-now<=3600) messages.add(zh?"有临时链接即将到期。":"A temporary link expires within an hour.");
    if (l.controls && (l.controls.recent??0)>=3 && l.controls.lastDenial>now-3600)
      messages.add(zh?"有地址出现多次密码错误，请检查访问记录。":"Repeated password failures. Check receiving addresses.");
  }
  if (data.overview ? data.overview.soon>0 : data.entries.some(e=>e.fileExpires>now && e.fileExpires-now<=3600 && e.status!=="done" && e.status!=="saved"))
    messages.add(zh?"有待处理文件将在一小时内到期。":"Pending files expire within an hour.");
  try {localStorage.setItem(key,JSON.stringify(next));} catch { /* optional */ }
  return [...messages];
}
