#!/usr/bin/env python3
"""Avi Day-0 변경 도구 — 계획(plan)과 적용(apply)을 분리한다.

  python3 tools/avi_ops.py summary                         # 핵심 설정 요약(JSON)
  python3 tools/avi_ops.py plan  dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1
  python3 tools/avi_ops.py apply dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1
  python3 tools/avi_ops.py plan  se-group --name Default-Group --vcpus 1 --memory 2048 --max-se 2 [--ha legacy]
  python3 tools/avi_ops.py plan  portal-cert --cn alb-a.site-a.vcf.lab --san 10.1.1.90

plan  : 현재값 → 목표값 차이만 보여준다(조회만, 자동 허용).
apply : 백업(backup/) → 변경 → 다시 조회해 확인 → state/changes.jsonl 기록. (Claude Code에서 승인 필요)
"""
import argparse
import ipaddress
import json
import sys
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from holo import STATE, client  # noqa: E402

CHANGES = STATE / "changes.jsonl"


# ---------------------------------------------------------------- helpers
def _addr(a):
    try:
        ipaddress.ip_address(a)
        return {"addr": a, "type": "V4"}
    except ValueError:
        return {"addr": a, "type": "DNS"}


def _uuid(ref):
    return ref.rstrip("/").split("/")[-1].split("#")[0] if ref else None


def _results(avi, path, **params):
    return avi.get(path, **params).get("results", [])


def _count(avi, path):
    r = avi.get(path, page_size=1)
    return r.get("count", len(r.get("results", [])))


def _log(op, target, before, after, backup):
    STATE.mkdir(exist_ok=True)
    rec = {"ts": datetime.now().isoformat(timespec="seconds"), "op": op, "target": target,
           "before": before, "after": after, "backup": str(backup) if backup else None}
    with CHANGES.open("a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def _show_diff(title, before, after):
    print(f"\n[{title}]")
    changed = False
    for k in after:
        b, a = before.get(k), after[k]
        mark = "  " if b == a else "→ "
        changed |= b != a
        print(f"  {mark}{k:16} {json.dumps(b, ensure_ascii=False)}  ⇒  {json.dumps(a, ensure_ascii=False)}")
    if not changed:
        print("  (변경 없음 — 이미 목표값)")
    return changed


# ---------------------------------------------------------------- summary
def summary(avi):
    sc = avi.get("/api/systemconfiguration")
    out = {"version": avi.version}
    try:
        out["cluster_state"] = avi.get("/api/cluster/runtime").get("cluster_state", {}).get("state")
    except RuntimeError as e:
        out["cluster_state"] = f"조회 실패: {e}"[:120]
    out["dns"] = [s.get("addr") for s in sc.get("dns_configuration", {}).get("server_list", [])]
    out["ntp"] = [s.get("server", {}).get("addr") for s in sc.get("ntp_configuration", {}).get("ntp_servers", [])]
    out["license_tier"] = sc.get("default_license_tier")
    refs = sc.get("portal_configuration", {}).get("sslkeyandcertificate_refs", [])
    certs = []
    for ref in refs:
        c = avi.get(f"/api/sslkeyandcertificate/{_uuid(ref)}")
        cert = c.get("certificate", {})
        certs.append({"name": c.get("name"),
                      "cn": cert.get("subject", {}).get("common_name"),
                      "san": cert.get("subject_alt_names", []),
                      "not_after": cert.get("not_after")})
    out["portal_cert"] = certs
    clouds = []
    for c in _results(avi, "/api/cloud"):
        try:
            st = avi.get(f"/api/cloud/{c['uuid']}/status")
        except RuntimeError:
            st = {}
        clouds.append({"name": c["name"], "vtype": c.get("vtype"),
                       "state": st.get("state"), "reason": st.get("reason")})
    out["clouds"] = clouds
    out["se_groups"] = [{"name": g["name"], "cloud": _uuid(g.get("cloud_ref")),
                         "vcpus_per_se": g.get("vcpus_per_se"), "memory_per_se": g.get("memory_per_se"),
                         "max_se": g.get("max_se"), "ha_mode": g.get("ha_mode")}
                        for g in _results(avi, "/api/serviceenginegroup")]
    out["counts"] = {k: _count(avi, f"/api/{k}") for k in ("serviceengine", "virtualservice", "pool")}
    return out


# ---------------------------------------------------------------- operations
def op_dns_ntp(avi, args, apply):
    sc = avi.get("/api/systemconfiguration")
    before = {"dns": [s.get("addr") for s in sc.get("dns_configuration", {}).get("server_list", [])],
              "ntp": [s.get("server", {}).get("addr") for s in sc.get("ntp_configuration", {}).get("ntp_servers", [])]}
    after = {"dns": args.dns, "ntp": args.ntp}
    if not _show_diff("DNS / NTP — systemconfiguration", before, after) or not apply:
        return
    bk = avi.backup("/api/systemconfiguration", "systemconfiguration")
    sc.setdefault("dns_configuration", {})["server_list"] = [_addr(a) for a in args.dns]
    sc.setdefault("ntp_configuration", {})["ntp_servers"] = [{"server": _addr(a)} for a in args.ntp]
    avi.put("/api/systemconfiguration", sc)
    now = avi.get("/api/systemconfiguration")
    got = {"dns": [s.get("addr") for s in now["dns_configuration"]["server_list"]],
           "ntp": [s["server"]["addr"] for s in now["ntp_configuration"]["ntp_servers"]]}
    _verify(got, after)
    _log("dns-ntp", "systemconfiguration", before, got, bk)


def op_se_group(avi, args, apply):
    groups = _results(avi, "/api/serviceenginegroup", name=args.name)
    if not groups:
        sys.exit(f"SE Group '{args.name}' 없음. summary로 이름을 확인하세요.")
    g = groups[0]
    keys = {"vcpus_per_se": args.vcpus, "memory_per_se": args.memory, "max_se": args.max_se}
    if args.ha == "legacy":
        keys["ha_mode"] = "HA_MODE_LEGACY_ACTIVE_STANDBY"
    after = {k: v for k, v in keys.items() if v is not None}
    before = {k: g.get(k) for k in after}
    if "ha_mode" in after and after["ha_mode"] != g.get("ha_mode"):
        vs = _count(avi, "/api/virtualservice")
        if vs:
            sys.exit(f"VS가 {vs}개 있어 ha_mode 변경을 거부합니다(CLAUDE.md 규칙).")
    if not _show_diff(f"SE Group '{args.name}'", before, after) or not apply:
        return
    bk = avi.backup(f"/api/serviceenginegroup/{g['uuid']}", f"serviceenginegroup_{args.name}")
    g.update(after)
    if "ha_mode" in after and after["ha_mode"] == "HA_MODE_LEGACY_ACTIVE_STANDBY":
        g["active_standby"] = True
    avi.put(f"/api/serviceenginegroup/{g['uuid']}", g)
    now = avi.get(f"/api/serviceenginegroup/{g['uuid']}")
    got = {k: now.get(k) for k in after}
    _verify(got, after)
    _log("se-group", f"serviceenginegroup/{args.name}", before, got, bk)


def op_portal_cert(avi, args, apply):
    sc = avi.get("/api/systemconfiguration")
    refs = sc.get("portal_configuration", {}).get("sslkeyandcertificate_refs", [])
    cur = avi.get(f"/api/sslkeyandcertificate/{_uuid(refs[0])}") if refs else {}
    cert = cur.get("certificate", {})
    before = {"cert": cur.get("name"), "cn": cert.get("subject", {}).get("common_name"),
              "san": cert.get("subject_alt_names", [])}
    want_san = [args.cn] + args.san
    if args.cn in before["san"] and before["cn"] == args.cn:
        print(f"\n[포털 인증서] 이미 CN/SAN에 {args.cn} 포함 — 변경 없음")
        return
    name = f"holoclaude-portal-{datetime.now():%Y%m%d-%H%M}"
    after = {"cert": name, "cn": args.cn, "san": want_san}
    _show_diff("포털 인증서 (self-signed 새로 생성 후 교체)", before, after)
    print("  ※ 교체 직후 Avi UI 세션이 끊길 수 있습니다(다시 로그인).")
    if not apply:
        return
    bk = avi.backup("/api/systemconfiguration", "systemconfiguration")
    new = avi.post("/api/sslkeyandcertificate", {
        "name": name, "type": "SSL_CERTIFICATE_TYPE_SYSTEM",
        "key_params": {"algorithm": "SSL_KEY_ALGORITHM_RSA", "rsa_params": {"key_size": "SSL_KEY_2048_BITS"}},
        "certificate": {"self_signed": True, "days_until_expire": 365,
                        "subject": {"common_name": args.cn}, "subject_alt_names": want_san},
    })
    sc.setdefault("portal_configuration", {})["sslkeyandcertificate_refs"] = [new["url"]]
    avi.put("/api/systemconfiguration", sc)
    now = avi.get("/api/systemconfiguration")["portal_configuration"]["sslkeyandcertificate_refs"]
    _verify({"cert_ref": _uuid(now[0])}, {"cert_ref": new["uuid"]})
    _log("portal-cert", "systemconfiguration.portal_configuration", before, after, bk)


def _verify(got, want):
    ok = all(got.get(k) == v for k, v in want.items())
    print(f"\n[확인] {'✅ 반영됨' if ok else '❌ 불일치'}: {json.dumps(got, ensure_ascii=False)}")
    if not ok:
        sys.exit(2)


# ---------------------------------------------------------------- CLI
def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("mode", choices=["summary", "plan", "apply"])
    p.add_argument("op", nargs="?", choices=["dns-ntp", "se-group", "portal-cert"])
    p.add_argument("--dns", type=lambda s: s.split(","), default=["10.1.10.129"])
    p.add_argument("--ntp", type=lambda s: s.split(","), default=["10.1.1.1"])
    p.add_argument("--name", default="Default-Group")
    p.add_argument("--vcpus", type=int)
    p.add_argument("--memory", type=int)
    p.add_argument("--max-se", dest="max_se", type=int)
    p.add_argument("--ha", choices=["legacy"])
    p.add_argument("--cn", default="alb-a.site-a.vcf.lab")
    p.add_argument("--san", type=lambda s: s.split(","), default=["10.1.1.90"])
    args = p.parse_args()

    avi = client("alb")
    if args.mode == "summary":
        print(json.dumps(summary(avi), indent=2, ensure_ascii=False))
        return
    if not args.op:
        p.error("plan/apply 에는 작업 이름이 필요합니다 (dns-ntp | se-group | portal-cert)")
    {"dns-ntp": op_dns_ntp, "se-group": op_se_group, "portal-cert": op_portal_cert}[args.op](
        avi, args, args.mode == "apply")


if __name__ == "__main__":
    main()
