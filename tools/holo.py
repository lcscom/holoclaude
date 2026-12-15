#!/usr/bin/env python3
"""holoclaude — Holodeck(VCF 9.1.1, site-a) API 도구. Python 표준 라이브러리 전용.

CLI (모두 읽기 전용):
  python3 tools/holo.py endpoints                 # 접속 대상 목록
  python3 tools/holo.py find <키워드>              # DNS 존에서 호스트 검색 (예: alb, 10.1.1.9)
  python3 tools/holo.py discover                  # DNS·443·로그인 점검 → state/discovery.md
  python3 tools/holo.py get <endpoint> <path>     # 예: get alb /api/cloud
                                                  #     get nsx-wld01 /policy/api/v1/infra/tier-1s
                                                  #     get vc-wld01 /api/vcenter/cluster
                                                  #     get sddcmanager /v1/domains

변경 작업은 Python 코드에서 client(...).post/patch/put/delete 로 수행한다(CLAUDE.md 승인 규칙 준수).

자격증명: 환경변수 > ~/.config/holoclaude/creds.env
  HOLO_PASS            공통 비밀번호
  <KEY>_PASS / <KEY>_USER   개별 덮어쓰기 (KEY = endpoint 이름 대문자, '-'→'_', 예: ALB_PASS, NSX_WLD01_PASS)
"""
import base64
import http.cookiejar
import json
import os
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INVENTORY = json.loads((ROOT / "holodeck" / "inventory.json").read_text(encoding="utf-8"))
STATE = ROOT / "state"
BACKUP = ROOT / "backup"
CREDS_FILE = Path.home() / ".config" / "holoclaude" / "creds.env"

_CTX = ssl.create_default_context()
_CTX.check_hostname = False      # 랩 self-signed 인증서
_CTX.verify_mode = ssl.CERT_NONE


# ---------------------------------------------------------------- credentials
def _load_creds_file():
    vals = {}
    if CREDS_FILE.exists():
        for line in CREDS_FILE.read_text(encoding="utf-8-sig").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                v = v.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
                    v = v[1:-1]
                vals[k.strip()] = v
    return vals


_FILE_CREDS = _load_creds_file()


def _cred(name):
    return os.environ.get(name) or _FILE_CREDS.get(name)


def creds_for(key):
    ep = endpoint(key)
    k = key.upper().replace("-", "_")
    user = _cred(f"{k}_USER") or ep.get("user")
    pw = _cred(f"{k}_PASS") or _cred("HOLO_PASS")
    if not pw:
        sys.exit(f"비밀번호 없음: {CREDS_FILE} 에 HOLO_PASS 를 넣거나 {k}_PASS 환경변수를 설정하세요 (./bootstrap.sh 가 생성).")
    return user, pw


def endpoint(key):
    try:
        return INVENTORY["endpoints"][key]
    except KeyError:
        sys.exit(f"알 수 없는 endpoint '{key}'. 사용 가능: {', '.join(INVENTORY['endpoints'])}")


# ---------------------------------------------------------------- base client
class Client:
    """JSON REST client with cookie jar. Subclasses implement login()."""

    def __init__(self, key):
        self.key = key
        self.ep = endpoint(key)
        # HOLO_<KEY>_URL 로 주소 덮어쓰기 가능 (예: tests/mock_avi.py 로 오프라인 시험)
        self.base = os.environ.get(f"HOLO_{key.upper().replace('-', '_')}_URL") or f"https://{self.ep['fqdn']}"
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),          # 랩 내부 주소는 외부 프록시를 타지 않음
            urllib.request.HTTPSHandler(context=_CTX),
            urllib.request.HTTPCookieProcessor(self.jar),
        )
        self.headers = {"Content-Type": "application/json", "Accept": "application/json"}
        self.login()

    def _cookie(self, name):
        return next((c.value for c in self.jar if c.name == name), "")

    def request(self, method, path, body=None, params=None, headers=None, raw=False):
        url = self.base + path
        if params:
            url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params)
        data = json.dumps(body).encode() if body is not None else None
        h = dict(self.headers, **(headers or {}))
        req = urllib.request.Request(url, data=data, method=method, headers=h)
        try:
            with self.opener.open(req, timeout=90) as r:
                text = r.read().decode(errors="replace")
        except urllib.error.HTTPError as e:
            raise RuntimeError(f"{method} {url} -> HTTP {e.code}: {e.read().decode(errors='replace')[:800]}") from None
        if raw:
            return text
        try:
            return json.loads(text) if text.strip() else {}
        except json.JSONDecodeError:
            return {"_text": text}

    def get(self, path, **params):
        return self.request("GET", path, params=params or None)

    def post(self, path, body=None):
        return self.request("POST", path, body)

    def put(self, path, body):
        return self.request("PUT", path, body)

    def patch(self, path, body):
        return self.request("PATCH", path, body)

    def delete(self, path):
        return self.request("DELETE", path)

    def backup(self, path, label=None):
        """현재 객체를 ./backup/<endpoint>_<label>_<UTC>.json 으로 저장하고 경로 반환."""
        BACKUP.mkdir(exist_ok=True)
        ts = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%f")[:-3] + "Z"   # 밀리초까지
        label = label or path.strip("/").replace("/", "_")
        p = BACKUP / f"{self.key}_{label}_{ts}.json"
        n = 1
        while p.exists():                                   # 같은 시각 백업이 있어도 덮어쓰지 않음
            p = BACKUP / f"{self.key}_{label}_{ts}_{n}.json"; n += 1
        p.write_text(json.dumps(self.get(path), indent=2, ensure_ascii=False), encoding="utf-8")
        return p

    def login(self):
        raise NotImplementedError


class Avi(Client):
    def login(self):
        user, pw = creds_for(self.key)
        self.headers["Referer"] = self.base
        self.request("POST", "/login", {"username": user, "password": pw})
        self.version = self.request("GET", "/api/initial-data")["version"]["Version"]
        self.headers["X-Avi-Version"] = self.version
        self.headers["X-CSRFToken"] = self._cookie("csrftoken")

    def patch_replace(self, path, fields):
        """Avi PATCH {"replace": fields}. 예: patch_replace('/api/systemconfiguration', {...})"""
        return self.patch(path, {"replace": fields})


class NSX(Client):
    def login(self):
        user, pw = creds_for(self.key)
        self.headers["Authorization"] = "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()


class VCenter(Client):
    def login(self):
        user, pw = creds_for(self.key)
        auth = "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()
        token = self.request("POST", "/api/session", headers={"Authorization": auth})
        self.headers["vmware-api-session-id"] = token if isinstance(token, str) else token.get("_text", "")


class SDDC(Client):
    def login(self):
        user, pw = creds_for(self.key)
        t = self.request("POST", "/v1/tokens", {"username": user, "password": pw})
        self.headers["Authorization"] = f"Bearer {t['accessToken']}"


class Ops(Client):
    def login(self):
        user, pw = creds_for(self.key)
        t = self.request("POST", "/suite-api/api/auth/token/acquire", {"username": user, "password": pw})
        self.headers["Authorization"] = f"OpsToken {t['token']}"


CLIENTS = {"avi": Avi, "nsx": NSX, "vcenter": VCenter, "sddc": SDDC, "ops": Ops}


def client(key):
    """예: client('alb'), client('nsx-wld01'), client('vc-wld01'), client('sddcmanager')"""
    api = endpoint(key).get("api")
    if api not in CLIENTS:
        sys.exit(f"'{key}'(api={api})는 API 클라이언트가 없습니다. 지원: " +
                 ", ".join(k for k, v in INVENTORY["endpoints"].items() if v.get("api") in CLIENTS))
    return CLIENTS[api](key)


# ---------------------------------------------------------------- discovery
def _resolve(fqdn):
    try:
        return socket.gethostbyname(fqdn)
    except OSError:
        return None


def _port_open(host, port=443, timeout=3):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def discover():
    STATE.mkdir(exist_ok=True)
    rows = []
    for key, ep in INVENTORY["endpoints"].items():
        ip = _resolve(ep["fqdn"])
        dns = "OK" if ip == ep["ip"] else (f"불일치({ip})" if ip else "실패")
        port = "OK" if _port_open(ep["ip"]) else "닫힘"
        login = "-"
        if ep.get("api") in CLIENTS and port == "OK":
            try:
                c = CLIENTS[ep["api"]](key)
                login = "OK" + (f" (Avi {c.version})" if isinstance(c, Avi) else "")
            except SystemExit as e:
                login = f"자격증명 없음: {e}"
            except Exception as e:  # noqa: BLE001
                login = "실패: " + str(e)[:120].replace("|", "/")
        rows.append((key, ep["fqdn"], ep["ip"], dns, port, login))
        print(f"{key:14} {ep['ip']:15} DNS:{dns:10} 443:{port:4} login:{login}")

    ts = datetime.now().strftime("%Y-%m-%d %H:%M")
    md = [f"# Holodeck 탐색 결과 ({ts})", "",
          "| endpoint | FQDN | IP | DNS | 443 | 로그인 |", "|---|---|---|---|---|---|"]
    md += [f"| {' | '.join(r)} |" for r in rows]
    md += ["", f"- 로컬 DNS 서버: {', '.join(_local_dns()) or '확인 불가'} (Holodeck 기대값: {', '.join(INVENTORY['network']['dns_servers'])})"]
    (STATE / "discovery.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print(f"\n→ {STATE / 'discovery.md'}")


def _local_dns():
    try:
        return [l.split()[1] for l in Path("/etc/resolv.conf").read_text().splitlines() if l.startswith("nameserver")]
    except OSError:
        return []


# ---------------------------------------------------------------- CLI
def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return
    cmd = argv[0]
    if cmd == "endpoints":
        for k, v in INVENTORY["endpoints"].items():
            print(f"{k:14} {v['fqdn']:32} {v['ip']:15} api={v.get('api','-'):9} user={v.get('user','')}")
    elif cmd == "find":
        q = argv[1].lower()
        for h in INVENTORY["dns_zone"]:
            if q in h["fqdn"].lower() or q in h["ip"] or q in h["group"].lower():
                print(f"{h['group']:30} {h['fqdn']:42} {h['ip']}")
    elif cmd == "discover":
        discover()
    elif cmd == "get" and len(argv) >= 3:
        print(json.dumps(client(argv[1]).get(argv[2]), indent=2, ensure_ascii=False))
    else:
        print(__doc__)
        sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1:])
