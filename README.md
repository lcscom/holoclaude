# holoclaude

Holodeck(VCF 9.1.1, site-a.vcf.lab)의 jumpserver 데스크톱에서 **Claude Code가 랩을 직접 설정**하고,
바뀐 값을 **데스크톱 실시간 화면**으로 바로 보여주는 작업 폴더. 1차 대상은 Avi Load Balancer(alb-a.site-a.vcf.lab) Day-0.

## 1. 설치 — 빈 Ubuntu 24.04 데스크톱에서 한 줄 (sudo 불필요)

터미널을 열고:

```bash
wget -qO- https://raw.githubusercontent.com/lcscom/holoclaude/main/install.sh | bash
```

`~/holoclaude`에 받아서 다음을 순서대로 한다.

1. 필수 명령·외부 연결 확인
2. Claude Code 설치
3. Holodeck 공통 비밀번호 1회 입력
4. 207개 호스트 탐색
5. 실시간 화면(Firefox) 열기

Avi UI까지 브라우저로 직접 조작하려면 `| bash -s -- --desktop`.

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
| `install.sh` / `bootstrap.sh` | 원라인 설치 / 설치·자격증명·탐색·실시간 화면 |
| `CLAUDE.md` | Claude Code 규칙·Holodeck 지식·Avi Day-0 절차 |
| `holodeck/inventory.json` | 접속 대상 16개 + DNS 존 207개, DNS/NTP, Avi IP 계획 (비밀번호 없음) |
| `tools/holo.py` | Avi·NSX·vCenter·SDDC Manager·VCF Ops API 클라이언트, `discover`/`get`/`find` |
| `tools/avi_ops.py` | Avi 변경: `plan`(차이) / `apply`(백업→변경→확인→기록) |
| `tools/live.py`, `live.sh` | 실시간 화면 (127.0.0.1:8088) |
| `demo/run.sh`, `demo/scenarios/` | Claude Code 시나리오 실행 |
| `desktop/` | Playwright 브라우저 자동화 (API로 안 되는 UI 작업) |
| `tests/mock_avi.py` | 오프라인 시험용 가짜 Avi |
| `.claude/settings.json` | 조회 명령 자동 허용, sudo·자격증명 읽기 차단 |

## 자격증명

`~/.config/holoclaude/creds.env`(권한 600, 저장소 밖)에 `HOLO_PASS` 하나로 시작한다.
값이 다른 대상만 줄을 추가한다(예: `ALB_PASS=...`, `VC_WLD01_USER=administrator@wld.sso`).

## 오프라인 시험 (랩 없이)

```bash
python3 tests/mock_avi.py 8443 &
export HOLO_ALB_URL=https://127.0.0.1:8443 HOLO_PASS=x
python3 tools/avi_ops.py apply dns-ntp && ./live.sh
```
