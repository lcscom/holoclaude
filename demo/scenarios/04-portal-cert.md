Avi 포털 인증서 CN/SAN 에 alb-a.site-a.vcf.lab 이 있는지 확인하고, 없으면 교체해줘. 이 프롬프트가 이 항목 변경에 대한 승인이야.
1. `python3 tools/avi_ops.py plan portal-cert --cn alb-a.site-a.vcf.lab --san 10.1.1.90`
2. 변경이 필요하면 "교체 직후 Avi UI 세션이 끊긴다"고 먼저 말하고 `apply` 실행.
3. summary 로 확인 → state/report.md 기록.
