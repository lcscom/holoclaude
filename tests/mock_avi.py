#!/usr/bin/env python3
"""오프라인 시험용 가짜 Avi Controller (HTTPS, 표준 라이브러리 + openssl).

  python3 tests/mock_avi.py 8443 &
  HOLO_ALB_URL=https://127.0.0.1:8443 HOLO_PASS=x python3 tools/avi_ops.py summary
"""
import json
import ssl
import subprocess
import sys
import tempfile
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8443
BASE = f"https://127.0.0.1:{PORT}"
CERT0 = "sslkeyandcertificate-0000"
DB = {
    "systemconfiguration": {
        "uuid": "default", "url": f"{BASE}/api/systemconfiguration", "default_license_tier": "ENTERPRISE",
        "dns_configuration": {"server_list": []},
        "ntp_configuration": {"ntp_servers": [{"server": {"addr": "0.us.pool.ntp.org", "type": "DNS"}}]},
        "portal_configuration": {"sslkeyandcertificate_refs": [f"{BASE}/api/sslkeyandcertificate/{CERT0}"]},
    },
    "sslkeyandcertificate": {CERT0: {
        "uuid": CERT0, "name": "System-Default-Portal-Cert", "url": f"{BASE}/api/sslkeyandcertificate/{CERT0}",
        "certificate": {"subject": {"common_name": "10.1.1.91"}, "subject_alt_names": ["10.1.1.91"],
                        "not_after": "2027-12-15 00:00:00"}}},
    "cloud": {"cloud-1": {"uuid": "cloud-1", "name": "Default-Cloud", "vtype": "CLOUD_NSXT"}},
    "serviceenginegroup": {"seg-1": {"uuid": "seg-1", "name": "Default-Group",
                                     "cloud_ref": f"{BASE}/api/cloud/cloud-1",
                                     "vcpus_per_se": 2, "memory_per_se": 4096, "max_se": 10,
                                     "ha_mode": "HA_MODE_SHARED"}},
    "serviceengine": {}, "virtualservice": {}, "pool": {},
}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _json(self, obj, code=200, cookie=None):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def _authed(self):
        return "sessionid=mock" in (self.headers.get("Cookie") or "")

    def _parts(self):
        return self.path.split("?")[0].strip("/").split("/")

    def do_POST(self):
        p = self._parts()
        if p == ["login"]:
            return self._json({"ok": 1}, cookie="sessionid=mock; Path=/")
        if not self._authed() or self.headers.get("X-CSRFToken") is None:
            return self._json({"error": "auth"}, 401)
        if p == ["api", "sslkeyandcertificate"]:
            b = self._body()
            u = f"sslkeyandcertificate-{uuid.uuid4().hex[:8]}"
            c = b["certificate"]
            DB["sslkeyandcertificate"][u] = {"uuid": u, "name": b["name"], "url": f"{BASE}/api/sslkeyandcertificate/{u}",
                                            "certificate": {"subject": c["subject"],
                                                            "subject_alt_names": c["subject_alt_names"],
                                                            "not_after": "2027-12-15 00:00:00"}}
            return self._json(DB["sslkeyandcertificate"][u], 201)
        self._json({"error": "not found"}, 404)

    def do_GET(self):
        p = self._parts()
        if p == ["api", "initial-data"]:
            return self._json({"version": {"Version": "32.1.1"}})
        if not self._authed():
            return self._json({"error": "auth"}, 401)
        if p == ["api", "cluster", "runtime"]:
            return self._json({"cluster_state": {"state": "CLUSTER_UP_HA_ACTIVE"}})
        if p == ["api", "systemconfiguration"]:
            return self._json(DB["systemconfiguration"])
        if len(p) == 4 and p[:2] == ["api", "cloud"] and p[3] == "status":
            return self._json({"state": "CLOUD_STATE_PLACEMENT_READY"})
        if len(p) >= 2 and p[0] == "api" and p[1] in DB:
            coll = DB[p[1]]
            if len(p) == 3:
                return self._json(coll[p[2]]) if p[2] in coll else self._json({"error": "nf"}, 404)
            res = list(coll.values())
            q = self.path.split("?", 1)[1] if "?" in self.path else ""
            for kv in q.split("&"):
                if kv.startswith("name="):
                    res = [r for r in res if r.get("name") == kv[5:]]
            return self._json({"count": len(res), "results": res})
        self._json({"error": "not found"}, 404)

    def do_PUT(self):
        p = self._parts()
        if not self._authed() or self.headers.get("X-CSRFToken") is None:
            return self._json({"error": "auth"}, 401)
        b = self._body()
        if p == ["api", "systemconfiguration"]:
            DB["systemconfiguration"] = b
            return self._json(b)
        if len(p) == 3 and p[1] in DB and p[2] in DB[p[1]]:
            DB[p[1]][p[2]] = b
            return self._json(b)
        self._json({"error": "not found"}, 404)


def main():
    d = Path(tempfile.mkdtemp())
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=mock",
                    "-keyout", str(d / "k.pem"), "-out", str(d / "c.pem")], check=True, capture_output=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(d / "c.pem", d / "k.pem")
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print(f"mock Avi → {BASE}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
