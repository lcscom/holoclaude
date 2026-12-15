Avi DNS/NTP 를 Holodeck 값으로 맞춰줘. 이 프롬프트가 이 항목 변경에 대한 승인이야.
1. `./live.sh` 로 실시간 화면이 떠 있는지 확인(없으면 띄움).
2. `python3 tools/avi_ops.py plan dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1` 로 차이를 보여줘.
3. 차이가 있으면 `python3 tools/avi_ops.py apply dns-ntp --dns 10.1.10.129 --ntp 10.1.1.1` 실행.
4. `python3 tools/avi_ops.py summary` 로 반영을 확인하고, 실시간 화면에 노란색으로 바뀐 걸 보라고 알려줘.
5. state/report.md 에 결과와 백업 파일 경로를 추가해.
