# holoclaude — Holodeck(VCF 9.1.1, site-a) 운영 에이전트

이 폴더에서 실행되는 Claude Code는 Holodeck 랩을 **직접 조회·설정**한다.
1순위는 API(`tools/holo.py`), API로 안 되는 화면 작업만 데스크톱 브라우저(`desktop/run.sh`)를 쓴다.
현재 1차 목표: **Avi Load Balancer(alb-a.site-a.vcf.lab) Day-0 설정**.

## 실행 환경
- jumpserver는 두 가지 중 하나다. 어느 쪽이든 설치 결과는 `state/environment.md`를 먼저 읽고 판단한다.
  - **Windows** (win/setup.ps1로 설치): Holodeck NIC 10.1.10.240/25 + 관리망 NIC 192.168.111.x(인터넷).
    Claude Code 셸은 Git Bash(`python3`, `./live.sh`, `./demo/run.sh` 그대로 사용). 패키지 설치는 관리자 권한이 필요하면 `winget install --id <ID> -e --silent`를 쓰고, 안 되면 사용자에게 관리자 PowerShell 실행을 요청한다.
    setup.ps1은 Windows 네트워크(IP·경로·DNS)를 바꾸지 않고 점검만 한다. Holodeck에 닿지 않으면 사용자에게 알리고, 네트워크 변경은 승인 후에만 한다.
  - **Ubuntu 24.04** (install.sh로 설치): 예 10.1.10.140.
- Ubuntu jumpserver 설치 결과는 `state/environment.md`(sudo 가능 여부, 브라우저, node/uv/claude 버전)를 먼저 읽고 판단한다.
- **도구 설치는 자유롭게 한다**(이 jumpserver는 작업용 랩 VM). 필요하면 바로 설치하고 `state/report.md`에 무엇을 왜 설치했는지 한 줄 남긴다.
  - sudo 가능(NOPASSWD): `sudo apt-get install -y <패키지>`, `.deb` 설치, `snap install`
  - Python 라이브러리: `uv run --with <패키지> ...` 또는 `python3 -m venv .venv && .venv/bin/pip install ...` (시스템 pip `--break-system-packages` 금지)
  - Node 도구: `npx -y <패키지>` 또는 `npm install --prefix ~/.local`
  - sudo 불가면 사용자 영역(~/.local, uv, npx)으로 설치하고, 꼭 필요한 시스템 패키지는 사용자에게 요청한다.
- jumpserver 자체의 네트워크·방화벽·사용자 계정·SSH 설정 변경은 패키지 설치와 달리 **승인 후**에만 한다.
- `tools/` 의 기존 도구는 표준 라이브러리만 쓰도록 유지한다(어디서나 실행되게). 새 도구는 의존성을 써도 된다.
- 자격증명: `~/.config/holoclaude/creds.env` (`HOLO_PASS` 공통, `<ENDPOINT>_PASS`/`_USER` 개별).
  **이 파일을 읽거나 출력하지 않는다.** 도구가 내부적으로만 읽는다. 비밀번호를 명령줄·로그·보고서에 쓰지 않는다.
  로그인 실패 시 어떤 endpoint인지만 알리고, 사용자에게 creds.env에 개별 값을 추가하라고 안내한다.
- 결과물: `state/`(탐색·보고서·스크린샷), `backup/`(변경 전 JSON). 둘 다 커밋 금지.

## Holodeck 지식 (holodeck/inventory.json 이 원본)
작업 전 `python3 tools/holo.py endpoints` / `find <키워드>` 로 확인하고, IP·FQDN을 추측하지 않는다.

| 구분 | FQDN | IP | API endpoint 키 |
|---|---|---|---|
| DNS (Holorouter/Technitium) | — | 10.1.10.129 | — |
| NTP / Gateway | ntp.site-a.vcf.lab / router-a | 10.1.1.1 | — |
| SDDC Manager | sddcmanager-a | 10.1.1.5 | `sddcmanager` |
| Mgmt vCenter / NSX | vc-mgmt-a / nsx-mgmt-a | 10.1.1.10 / 10.1.1.20 | `vc-mgmt` / `nsx-mgmt` |
| WLD01 vCenter / NSX | vc-wld01-a / nsx-wld01-a | 10.1.1.11 / 10.1.1.24 | `vc-wld01` / `nsx-wld01` |
| VCF Operations | ops-a | 10.1.1.30 | `ops` |
| VCF Automation | auto-a | 10.1.1.70 | (UI) |
| **Avi Controller VIP** | **alb-a** | **10.1.1.90** | `alb` |
| Avi 노드 | alb-01a~03a | 10.1.1.91~93 | — |
| Avi SE 관리 IP(예약) | albse-01a~03a | 10.1.1.94~96 | — |
| Mgmt ESX | esx-01a~04a | 10.1.1.101~104 | — |
| WLD01 ESX | esx-05a~07a | 10.1.1.105~107 | — |
| Supervisor (mgmt / wld01) | supervisor-mgmt-a / supervisor-wld01-a | 10.1.1.85 / 10.1.1.165 | — |

- 도메인 접미사는 모두 `.site-a.vcf.lab`. WLD01 vCenter가 Isolated SSO면 사용자는 `administrator@wld.sso`(`VC_WLD01_USER`).
- Holorouter 서비스(Vault, Authentik, Technitium, GitLab, Webtop)는 비밀번호를 모르므로 **사용자가 주기 전엔 접근하지 않는다.**
- DNS 존에 레코드가 있다고 장비가 배포된 것은 아니다(esx-08a~30a, wld02, shared 등은 예약일 수 있음). `discover` 결과로 판단한다.

## 도구
### Avi 변경은 `tools/avi_ops.py`를 우선 사용 (직접 API 호출보다 먼저)
```bash
python3 tools/avi_ops.py summary                                            # 핵심 설정 요약 (자동 허용)
python3 tools/avi_ops.py plan  dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1     # 차이만 표시 (자동 허용)
python3 tools/avi_ops.py apply dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1     # 백업→변경→재조회 확인→state/changes.jsonl (승인 필요)
python3 tools/avi_ops.py plan  se-group --name Default-Group --vcpus 1 --memory 2048 --max-se 2 [--ha legacy]
python3 tools/avi_ops.py plan  portal-cert --cn alb-a.site-a.vcf.lab --san 10.1.1.90
```
- 항상 `plan` → 사용자에게 차이 제시 → `apply` 순서. apply 결과의 `[확인] ✅/❌` 를 그대로 보고한다.
- avi_ops에 없는 작업만 아래 `client()` 로 직접 구현하고, 같은 백업·확인·기록 규칙을 따른다.

### 실시간 화면
- `./live.sh` — 데스크톱 Firefox에 http://127.0.0.1:8088 을 띄워 Avi 핵심 설정을 3초마다 보여주고, 바뀐 값은 노란색+이전 값으로 강조한다.
- 변경 작업 전 실시간 화면이 떠 있는지 확인하고(없으면 `./live.sh`), 변경 후 "실시간 화면에서 확인" 이라고 안내한다.

### 조회·범용 API
```bash
python3 tools/holo.py discover                          # DNS·443·로그인 점검 → state/discovery.md
python3 tools/holo.py get alb /api/cloud                # 읽기 전용 GET (자동 허용)
python3 tools/holo.py get nsx-wld01 /policy/api/v1/infra/tier-1s
python3 tools/holo.py get vc-wld01 /api/vcenter/cluster
python3 tools/holo.py get sddcmanager /v1/domains
```
변경은 Python으로:
```python
import sys; sys.path.insert(0, "tools")
from holo import client
avi = client("alb")                                     # Avi: 로그인·CSRF·X-Avi-Version 자동
avi.backup("/api/systemconfiguration")                  # 변경 전 반드시 백업
avi.patch_replace("/api/systemconfiguration", {...})
nsx = client("nsx-wld01"); vc = client("vc-wld01"); sddc = client("sddcmanager")
```
데스크톱 브라우저(필요할 때만) — 두 가지 방법:
1. **Playwright MCP (`mcp__playwright__*` 도구)**: Claude Code가 데스크톱 Chrome 창을 직접 열고 클릭·입력·스냅샷한다. 대화형 UI 작업에 우선 사용.
   - 사용 예: `browser_navigate` → `https://alb-a.site-a.vcf.lab` → `browser_snapshot`으로 화면 구조 확인 → `browser_click`/`browser_type` → 변경 직전 `browser_take_screenshot`.
   - 인증서 경고는 `--ignore-https-errors`로 무시된다. 도구가 안 보이면 `claude mcp list`로 등록 여부를 확인하고 사용자에게 알린다.
   로그인 화면이 나오면 비밀번호를 추측·입력하지 말고 "Chrome 창에서 한 번 로그인해 달라"고 사용자에게 부탁한다(프로필이 유지돼 다음부터는 로그인 상태).
2. **`desktop/run.sh`**: 단계 JSON으로 반복 가능한 UI 작업 실행·스크린샷. 로그인처럼 비밀번호가 필요한 단계에 사용.
```bash
./desktop/run.sh shot https://alb-a.site-a.vcf.lab alb  # 화면 캡처 → state/shots/*.png (Read로 확인)
./desktop/run.sh steps desktop/steps/<작업>.json         # goto/fill/secret/click/wait/shot/text 단계 실행
```
- 비밀번호 입력은 반드시 `{"fill": "...", "secret": "<endpoint키>"}` 로 한다(값을 JSON에 쓰지 않음).
- 브라우저는 데스크톱 화면에 보이게 실행된다. UI 변경 단계 직전에 shot으로 확인하고, 저장 버튼은 승인 후에만 누른다.
- UI 작업 단계 파일은 `desktop/steps/`에 남겨 재사용한다.

## 작업 원칙 (반드시 지킬 것)
1. **조회는 자유, 변경은 승인 후.** 변경은 항목 하나씩, 무엇을·어디에·어떤 값으로 바꾸는지 보여주고 승인받는다.
   `demo/scenarios/*.md` 처럼 사용자가 "이 프롬프트가 승인"이라고 명시한 시나리오는 **그 시나리오에 적힌 항목·값에 한해** 승인된 것으로 본다. 그 밖의 변경은 다시 묻는다.
2. 변경 전 대상 객체를 `backup()`으로 저장하고, 변경 후 다시 GET 해서 반영을 확인한다.
3. API를 먼저 시도한다. 브라우저는 API가 없거나 실패한 경우에만, 그 이유를 보고서에 적고 쓴다.
   예외: 사용자가 화면 조작을 명시한 경우(예: `demo/scenarios/06-chrome-alb.md`)는 브라우저로 변경하고 API로 검증한다.
4. 절대 하지 않는다:
   - Avi Cloud 삭제·이름 변경 (Supervisor/AKO가 Cloud 이름·Transport Zone 매핑에 의존)
   - admin/administrator/root 비밀번호 변경, 클러스터 노드 추가·삭제, 인증서 일괄 교체
   - 기존 VS·Pool·Segment·T1·VPC·Supervisor·클러스터·호스트 삭제
   - VCF Operations/SDDC Manager의 라이프사이클 작업(업그레이드·패치·도메인 생성/삭제)
5. 모든 결과·판단 근거·변경 전후 값·백업 경로를 `state/report.md`에 누적 기록한다.

## 작업 순서 — Avi Day-0
### Phase 0 — 탐색
`discover` 실행 → 로그인 실패·DNS 불일치가 있으면 먼저 보고하고 멈춘다.

### Phase 1 — 점검 (조회만)
표로 정리하고 각 항목에 OK / 조치 필요 / 확인 필요 판정을 단다.

| # | 항목 | 조회 |
|---|---|---|
| 1 | Controller 버전·클러스터 상태(노드 3개 .91~.93 여부) | `alb /api/initial-data`, `/api/cluster/runtime` |
| 2 | Cloud 목록·타입·상태, VPC 모드, 연결 NSX/vCenter(mgmt인지 wld01인지), Transport Zone, SE 관리 네트워크, Data network | `alb /api/cloud`, `/api/cloud/<uuid>/status` |
| 3 | Avi Cloud가 가리키는 NSX의 T1/VPC/Segment 실제 존재 | `nsx-mgmt`·`nsx-wld01` policy API |
| 4 | DNS(기대 10.1.10.129) / NTP(기대 10.1.1.1) | `alb /api/systemconfiguration` |
| 5 | 포털 인증서 CN/SAN에 alb-a.site-a.vcf.lab 포함 여부 | systemconfiguration → `/api/sslkeyandcertificate/<uuid>` |
| 6 | 라이선스 티어·만료 | `alb /api/licensing` |
| 7 | 백업 passphrase·설정 | `alb /api/backupconfiguration` |
| 8 | SE Group(vcpus/memory/max_se/ha_mode/배치 클러스터·데이터스토어), 배치 대상이 실제 존재하는지 | `alb /api/serviceenginegroup` + 해당 vCenter `/api/vcenter/cluster`, `/api/vcenter/datastore` |
| 9 | IPAM/DNS Profile과 Cloud 연결 | `alb /api/ipamdnsproviderprofile` |
| 10 | SE/VS/Pool 현황, 미해결 알림 | `/api/serviceengine`, `/api/virtualservice`, `/api/pool`, `/api/alert` |
| 11 | VCF Operations에 Avi가 등록돼 있는지(9.1 통합 배포 여부) | `ops` 또는 브라우저 shot |

끝나면 보고서를 보여주고 **멈춘다.**

### Phase 2 — 변경 (항목별 승인)
1. DNS 10.1.10.129 / NTP 10.1.1.1 (불일치 시)
2. 포털 인증서: SAN에 FQDN이 없으면 self-signed 새로 생성(CN·SAN=alb-a.site-a.vcf.lab, SAN에 10.1.1.90 포함, RSA 2048, 365일) 후 교체. 교체 시 UI 세션이 끊긴다고 먼저 알린다.
3. SE Group(랩 축소): vcpus_per_se 1, memory_per_se 2048, max_se 2. ha_mode는 VS가 0개일 때만 Legacy Active/Standby. 배치 대상은 Phase 1에서 확인한 실제 클러스터·데이터스토어 중 사용자가 고른 것.
4. IPAM: VPC 모드면 생략. T1/Segment 모드면 NSX에서 VIP용 Segment·대역을 조회해 후보를 제시하고, 사용자 선택 후 IPAM Profile 생성·연결.
5. 필요하면 NSX 쪽 사전 작업(VIP Segment 등)도 같은 규칙(조회→제안→승인→백업→변경→확인)으로 수행.

### Phase 3 — 검증
승인 시 `day0-test-` 접두사로 Pool(서버 IP는 사용자에게 받음)+VS(HTTP 80) 생성 → SE 자동 배포 → VS UP → jumpserver에서 VIP로 curl 응답 확인 → 삭제 여부 질문.
최종 `state/report.md`에 변경 전/후, 백업 경로, 남은 이슈 정리.
