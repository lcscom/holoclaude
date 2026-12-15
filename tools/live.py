#!/usr/bin/env python3
"""Avi 실시간 화면 — 데스크톱 브라우저에서 설정값이 바뀌는 순간을 보여준다.

  python3 tools/live.py            # http://127.0.0.1:8088 (3초마다 Avi 조회)
  ./live.sh                        # 백그라운드 실행 + Firefox로 열기

- 직전 값과 달라진 항목은 노란색으로 강조하고 '이전 값'을 함께 표시한다(60초 유지).
- state/changes.jsonl(avi_ops apply 기록)을 하단 '변경 기록'에 보여준다.
"""
import json
import os
import sys
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from holo import STATE, client  # noqa: E402
from avi_ops import CHANGES, summary  # noqa: E402

PORT = int(os.environ.get("HOLO_LIVE_PORT", "8088"))
INTERVAL = float(os.environ.get("HOLO_LIVE_INTERVAL", "3"))
HIGHLIGHT_SEC = 60

_state = {"summary": None, "error": None, "updated": None, "changed": {}}
_lock = threading.Lock()


def _flatten(d, prefix=""):
    out = {}
    if isinstance(d, dict):
        for k, v in d.items():
            out.update(_flatten(v, f"{prefix}{k}."))
    elif isinstance(d, list) and d and all(isinstance(x, dict) for x in d):
        # 포털 인증서는 교체 시 이름이 바뀌므로 위치(0,1..)로, 나머지는 이름으로 비교
        by_pos = prefix == "portal_cert." or not all("name" in x for x in d)
        for i, x in enumerate(d):
            out.update(_flatten(x, f"{prefix}{i if by_pos else x['name']}."))
    else:
        out[prefix[:-1]] = d
    return out


def poller():
    avi, prev = None, {}
    while True:
        try:
            avi = avi or client("alb")
            s = summary(avi)
            flat = _flatten(s)
            now = time.time()
            with _lock:
                if prev:
                    for k, v in flat.items():
                        if k in prev and prev[k] != v:
                            _state["changed"][k] = {"old": prev[k], "at": now}
                _state["changed"] = {k: v for k, v in _state["changed"].items() if now - v["at"] < HIGHLIGHT_SEC}
                _state.update(summary=s, error=None, updated=datetime.now().strftime("%H:%M:%S"))
            prev = flat
        except SystemExit as e:
            with _lock:
                _state["error"] = str(e)
        except Exception as e:  # noqa: BLE001  세션 만료·인증서 교체 등 → 재로그인
            avi = None
            with _lock:
                _state["error"] = f"{type(e).__name__}: {e}"[:300]
        time.sleep(INTERVAL)


def _changes_tail(n=15):
    if not CHANGES.exists():
        return []
    lines = CHANGES.read_text(encoding="utf-8").splitlines()[-n:]
    return [json.loads(l) for l in reversed(lines) if l.strip()]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, body, ctype):
        b = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path.startswith("/api/state"):
            with _lock:
                data = dict(_state, changes=_changes_tail())
            self._send(json.dumps(data, ensure_ascii=False, default=str), "application/json")
        else:
            self._send(PAGE, "text/html")


PAGE = r"""<!doctype html><html lang="ko"><head><meta charset="utf-8">
<title>holoclaude · Avi Live</title>
<style>
:root{--bg:#0f1419;--card:#1a2129;--line:#2a3440;--fg:#e6edf3;--mute:#8b98a5;--hi:#ffd33d;--ok:#3fb950;--bad:#f85149}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,"Noto Sans KR",sans-serif}
header{display:flex;justify-content:space-between;align-items:center;padding:14px 22px;border-bottom:1px solid var(--line)}
h1{font-size:18px;margin:0}.mute{color:var(--mute)}.dot{display:inline-block;width:9px;height:9px;border-radius:50%;background:var(--ok);margin-right:6px}
main{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:14px;padding:18px 22px}
section{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 16px}
h2{font-size:13px;letter-spacing:.04em;text-transform:uppercase;color:var(--mute);margin:0 0 8px}
.row{display:flex;justify-content:space-between;gap:12px;padding:5px 6px;border-radius:6px;transition:background .4s}
.row .k{color:var(--mute)}.row .v{font-family:ui-monospace,monospace;text-align:right;word-break:break-all}
.row.hi{background:rgba(255,211,61,.16);outline:1px solid var(--hi)}.old{display:block;font-size:12px;color:var(--hi);text-decoration:line-through}
.wide{grid-column:1/-1}table{width:100%;border-collapse:collapse;font-size:13px;table-layout:fixed}td,th{padding:6px;border-bottom:1px solid var(--line);text-align:left;vertical-align:top;overflow-wrap:anywhere}td:nth-child(4),td:nth-child(5){font-family:ui-monospace,monospace;font-size:12px}
.err{color:var(--bad)}
</style></head><body>
<header><h1>holoclaude · Avi Live <span class="mute">alb-a.site-a.vcf.lab</span></h1><div id="st" class="mute">연결 중…</div></header>
<main id="m"></main>
<script>
const esc=s=>String(s??"—").replace(/[&<>]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;"}[c]));
const fmt=v=>Array.isArray(v)?(v.length?v.join(", "):"—"):(v===null||v===undefined?"—":v);
function row(key,label,val,ch){const c=ch[key];return `<div class="row${c?" hi":""}"><span class="k">${esc(label)}</span><span class="v">${esc(fmt(val))}${c?`<span class="old">${esc(fmt(c.old))}</span>`:""}</span></div>`}
async function tick(){
 try{const r=await fetch("/api/state");const d=await r.json();const s=d.summary,ch=d.changed||{};
  document.getElementById("st").innerHTML=d.error?`<span class="err">⚠ ${esc(d.error)}</span>`:`<span class="dot"></span>갱신 ${esc(d.updated)}`;
  if(!s){return}
  let h=`<section><h2>Controller</h2>${row("version","버전",s.version,ch)}${row("cluster_state","클러스터",s.cluster_state,ch)}${row("license_tier","라이선스",s.license_tier,ch)}
   ${row("counts.serviceengine","SE",s.counts.serviceengine,ch)}${row("counts.virtualservice","VS",s.counts.virtualservice,ch)}${row("counts.pool","Pool",s.counts.pool,ch)}</section>`;
  h+=`<section><h2>DNS / NTP</h2>${row("dns","DNS",s.dns,ch)}${row("ntp","NTP",s.ntp,ch)}</section>`;
  h+=`<section><h2>포털 인증서</h2>${(s.portal_cert||[]).map((c,i)=>row(`portal_cert.${i}.name`,"이름",c.name,ch)+row(`portal_cert.${i}.cn`,"CN",c.cn,ch)+row(`portal_cert.${i}.san`,"SAN",c.san,ch)+row(`portal_cert.${i}.not_after`,"만료",c.not_after,ch)).join("")}</section>`;
  h+=`<section><h2>Cloud</h2>${(s.clouds||[]).map(c=>row(`clouds.${c.name}.state`,`${c.name} (${c.vtype})`,c.state,ch)).join("")}</section>`;
  h+=`<section><h2>SE Group</h2>${(s.se_groups||[]).map(g=>`<div class="mute" style="margin-top:6px">${esc(g.name)}</div>`+["vcpus_per_se","memory_per_se","max_se","ha_mode"].map(k=>row(`se_groups.${g.name}.${k}`,k,g[k],ch)).join("")).join("")}</section>`;
  h+=`<section class="wide"><h2>변경 기록 (avi_ops apply)</h2><table><colgroup><col style="width:9%"><col style="width:8%"><col style="width:15%"><col style="width:27%"><col style="width:27%"><col style="width:14%"></colgroup><tr><th>시각</th><th>작업</th><th>대상</th><th>이전</th><th>이후</th><th>백업</th></tr>${(d.changes||[]).map(c=>`<tr><td>${esc(c.ts)}</td><td>${esc(c.op)}</td><td>${esc(c.target)}</td><td>${esc(JSON.stringify(c.before))}</td><td>${esc(JSON.stringify(c.after))}</td><td class="mute">${esc((c.backup||"").split("/").pop())}</td></tr>`).join("")||'<tr><td colspan=6 class="mute">아직 없음</td></tr>'}</table></section>`;
  document.getElementById("m").innerHTML=h;
 }catch(e){document.getElementById("st").innerHTML=`<span class="err">live 서버 응답 없음</span>`}
}
tick();setInterval(tick,2000);
</script></body></html>"""


def main():
    STATE.mkdir(exist_ok=True)
    threading.Thread(target=poller, daemon=True).start()
    print(f"holoclaude live → http://127.0.0.1:{PORT}  (Ctrl+C 종료)")
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()


if __name__ == "__main__":
    main()
