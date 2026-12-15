Chrome 화면으로 Avi(ALB) DNS/NTP를 직접 설정해줘. 이 프롬프트가 "DNS 10.1.10.129 / NTP 10.1.1.1" 변경에 대한 승인이야. 그 밖의 설정은 바꾸지 마.

1. `./live.sh` 로 실시간 화면을 띄우고, `python3 tools/avi_ops.py plan dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1` 로 현재값과 차이를 먼저 보여줘.
   차이가 없으면 "이미 목표값"이라고 말하고 화면 확인(3번의 스크린샷)만 하고 끝내.
2. 백업: `python3 -c "import sys;sys.path.insert(0,'tools');from holo import client;print(client('alb').backup('/api/systemconfiguration','systemconfiguration'))"`
3. Playwright MCP(`mcp__playwright__*`)로 Chrome을 조작해:
   - `browser_navigate` → https://alb-a.site-a.vcf.lab
   - 로그인 화면이면 비밀번호를 입력하지 말고 "Chrome 창에서 admin 으로 로그인해 주세요"라고 말한 뒤 내가 "로그인했어"라고 할 때까지 기다려.
   - 상단 메뉴에서 Administration → System Settings 로 이동(메뉴 이름은 `browser_snapshot`으로 확인).
   - DNS/NTP 항목 편집(Edit) → DNS Resolver에 10.1.10.129, NTP Server에 10.1.1.1 만 남기고 저장(Save).
   - 저장 전과 후에 `browser_take_screenshot` 으로 화면을 남겨.
   - 화면 구조가 예상과 다르면 추측해서 누르지 말고, snapshot 내용을 보여주고 물어봐.
4. 검증: `python3 tools/avi_ops.py summary` 로 dns/ntp 값이 바뀌었는지 API로 확인하고, 실시간 화면에서 노란색으로 바뀐 것도 확인하라고 알려줘.
   UI 저장이 실패하면 `python3 tools/avi_ops.py apply dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1` 로 API 적용해.
5. state/report.md 에 "UI로 변경", 변경 전/후 값, 백업 경로, 스크린샷 시각을 기록해.
