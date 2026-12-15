# holoclaude

Holodeck(VCF 9.1.1, site-a.vcf.lab)의 jumpserver 데스크톱에서 **Claude Code가 랩을 직접 설정**하고,
바뀐 값을 **데스크톱 실시간 화면**으로 바로 보여주는 작업 폴더. 1차 대상은 Avi Load Balancer(alb-a.site-a.vcf.lab) Day-0.

## Windows jump VM (권장: NIC 2개)

- Ethernet0: Holodeck 포트그룹, 10.1.10.240
- Ethernet1: 관리망, 192.168.111.177 (인터넷)
- 이미 설정된 IP는 그대로 둔다.

**관리자 PowerShell**에서 한 줄:

```powershell
[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/lcscom/holoclaude/main/win/setup.ps1 | iex
```

순서대로 다음을 진행한다.

1. **네트워크 점검만 한다**(IP·경로·DNS는 바꾸지 않음).
   - `alb-a.site-a.vcf.lab` 이름 조회, Avi 443, 인터넷을 확인한다.
   - 안 되는 항목이 있으면 고칠 명령을 화면에 보여준다.
   - 자동으로 고치려면 `$env:HOLO_FIX_NET='1'`을 먼저 실행하고 이 스크립트를 실행한다.
2. **한글 글꼴(D2Coding)**: 영문 Windows Server는 콘솔에 한글 글꼴이 없어 □로 보인다. D2Coding을 설치하고 새 콘솔과 Git Bash 기본 글꼴로 지정한다(새로 연 창부터 적용). 설치 화면 메시지는 일부러 영어로 출력한다.
3. **패키지**: Git for Windows(Git Bash), Python 3(+`python3.exe`), Node.js LTS, Google Chrome, uv를 설치한다. winget이 없으면(Windows Server 2019) 공식 다운로드로 설치한다.
4. **Claude Code와 Playwright MCP**: Claude Code가 Chrome을 직접 조작하도록 등록한다.
5. **마무리**: 저장소를 `%USERPROFILE%\holoclaude`에 받고, 자격증명을 입력받은 뒤, 탐색을 실행하고 실시간 화면을 Chrome으로 연다.

다시 실행해도 안전하다. 설치 후 **Git Bash**에서:

```bash
cd ~/holoclaude
./demo/run.sh 02-dns-ntp --auto
claude "Chrome으로 Avi UI(https://alb-a.site-a.vcf.lab)를 열고 Administration > System Settings 의 DNS/NTP 값을 확인해줘"
```

## 0. 새 Ubuntu VM 네트워크 (Holodeck 포트그룹에 vNIC 1개)

바깥 vCenter에서 VM의 vNIC를 Holodeck 포트그룹(예: `VDS-ESX10-HoloPG`)에 VLAN 없이 연결한다. 그러면 Holodeck untagged 대역 10.1.10.128/25에 들어간다(게이트웨이·DNS는 holorouter 10.1.10.129).
아직 인터넷이 안 되므로 VM 콘솔에서 아래 한 줄을 직접 입력한다(NetworkManager 기준).

```bash
C=$(nmcli -g NAME,TYPE con show | grep ethernet | head -1 | cut -d: -f1); sudo nmcli con mod "$C" ipv4.method manual ipv4.addresses 10.1.10.140/25 ipv4.gateway 10.1.10.129 ipv4.dns 10.1.10.129 ipv4.dns-search site-a.vcf.lab; sudo nmcli con up "$C"
```

인터넷이 되면 `net/holo-net.sh`로 netplan 고정, 점검(Avi·DNS·인터넷)을 하고, 필요하면 2-NIC 구성으로 바꾼다.

```bash
wget -qO holo-net.sh https://raw.githubusercontent.com/lcscom/holoclaude/main/net/holo-net.sh && chmod +x holo-net.sh
./holo-net.sh --dry-run                       # 미리보기
sudo ./holo-net.sh                            # 1-NIC: 10.1.10.140/25, default → 10.1.10.129
sudo ./holo-net.sh --mgmt-if ens34 --mgmt-ip <IP/prefix> --mgmt-gw <GW> --mgmt-dns <DNS>   # 2-NIC
```

## 1. 설치 — 빈 Ubuntu 24.04 데스크톱에서 한 줄

터미널을 열고:

```bash
wget -qO- https://raw.githubusercontent.com/lcscom/holoclaude/main/install.sh | bash
```

`~/holoclaude`에 받아서 다음을 순서대로 진행한다.

1. **sudo 확인**: 비밀번호를 한 번 묻는다. 이어서 Claude Code가 이후에도 비밀번호 없이 패키지를 설치하게 할지 묻는다(기본 Y, 랩 전용).
2. **기본 패키지**: git, curl, jq, python3-venv/pip, dnsutils, Node.js/npm 등
3. **Claude Code, uv**
4. **브라우저**: Chrome/Chromium이 없으면 Google Chrome(Chromium 기반)을 설치한다. 그게 안 되면 Playwright Chromium과 필요한 라이브러리를 설치한다.
5. **Playwright MCP 등록**: Claude Code가 데스크톱 Chrome 창을 직접 클릭하고 입력할 수 있게 한다.
6. **자격증명**: Holodeck 공통 비밀번호를 한 번 입력한다.
7. **탐색과 실시간 화면**: 207개 호스트를 탐색하고 실시간 화면을 연다. 설치 결과는 `state/environment.md`에 남는다.

sudo가 안 되는 계정이면 사용자 영역(~/.local)에 설치할 수 있는 것만 설치하고 계속 진행한다.
Claude Code는 이후 작업에 필요한 도구도 직접 설치한다. apt, uv, npx, venv 설치는 묻지 않고 바로 하도록 허용돼 있다.

## 2. 시연 — Claude Code가 설정을 바꾸고 화면에 바로 반영

새 터미널에서(실시간 화면 창은 옆에 띄워 둔 채로):

```bash
cd ~/holoclaude && source ~/.bashrc
./demo/run.sh list               # 시나리오 목록
./demo/run.sh 00-discover        # 탐색 결과 요약
./demo/run.sh 01-audit           # 점검 11개 항목 (조회만)
./demo/run.sh 02-dns-ntp         # DNS 10.1.10.129 / NTP 10.1.1.1 로 변경
./demo/run.sh 03-se-group        # SE Group 1 vCPU / 2 GB / max 2
./demo/run.sh 04-portal-cert     # 포털 인증서 CN·SAN = alb-a.site-a.vcf.lab
./demo/run.sh 05-day0-all        # 전체를 항목별 승인받으며 진행
./demo/run.sh 06-chrome-alb      # Claude Code가 Chrome으로 Avi UI를 열어 DNS/NTP 설정(클릭마다 승인) → API로 검증
```

- 기본: `apply` 직전에 Claude Code가 승인을 묻는다.
- `--auto` (예: `./demo/run.sh 02-dns-ntp --auto`): 시연용. `avi_ops apply`까지 묻지 않고 바로 실행한다.
- 바뀐 값은 실시간 화면(http://127.0.0.1:8088)에서 노란색으로 표시되고, 이전 값이 취소선으로 같이 보인다.
- 아래 변경 기록에 백업 파일 이름이 쌓인다.

Claude Code를 직접 쓸 때는 `cd ~/holoclaude && claude` 후 자유롭게 지시하면 된다. 규칙은 `CLAUDE.md`를 따른다.

## 3. 직접 명령으로 쓰기

```bash
python3 tools/avi_ops.py summary
python3 tools/avi_ops.py plan  dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1
python3 tools/avi_ops.py apply dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1
python3 tools/holo.py get nsx-wld01 /policy/api/v1/infra/tier-1s
./live.sh stop
```

## 구성

| 경로 | 역할 |
|---|---|
| `net/holo-net.sh` | Holodeck 포트그룹 VM의 netplan 설정·점검 (1-NIC/2-NIC) |
| `win/setup.ps1` | Windows jump VM 원라인 설치(네트워크·패키지·Chrome·Claude Code·MCP) |
| `install.sh` / `bootstrap.sh` | 원라인 설치 / 설치·자격증명·탐색·실시간 화면 |
| `CLAUDE.md` | Claude Code 규칙·Holodeck 지식·Avi Day-0 절차 |
| `holodeck/inventory.json` | 접속 대상 16개 + DNS 존 207개, DNS/NTP, Avi IP 계획 (비밀번호 없음) |
| `tools/holo.py` | Avi·NSX·vCenter·SDDC Manager·VCF Ops API 클라이언트, `discover`/`get`/`find` |
| `tools/avi_ops.py` | Avi 변경: `plan`(차이) / `apply`(백업→변경→확인→기록) |
| `tools/live.py`, `live.sh` | 실시간 화면 (127.0.0.1:8088) |
| `demo/run.sh`, `demo/scenarios/` | Claude Code 시나리오 실행 |
| `desktop/` | Playwright 단계 실행·스크린샷 (Playwright MCP와 함께 UI 작업용) |
| `tests/mock_avi.py` | 오프라인 시험용 가짜 Avi |
| `.claude/settings.json` | 조회·패키지 설치·브라우저 조회 자동 허용, 자격증명 읽기·삭제·방화벽 변경 차단 |

## 자격증명

`~/.config/holoclaude/creds.env`(권한 600, 저장소 밖)에 `HOLO_PASS` 하나로 시작한다.
값이 다른 대상만 줄을 추가한다(예: `ALB_PASS=...`, `VC_WLD01_USER=administrator@wld.sso`).

## 오프라인 시험 (랩 없이)

```bash
python3 tests/mock_avi.py 8443 &
export HOLO_ALB_URL=https://127.0.0.1:8443 HOLO_PASS=x
python3 tools/avi_ops.py apply dns-ntp && ./live.sh
```
