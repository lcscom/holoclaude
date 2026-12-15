Avi SE Group 을 랩 크기로 줄여줘. 이 프롬프트가 이 항목 변경에 대한 승인이야.
1. `python3 tools/avi_ops.py summary` 로 SE Group 이름과 VS 개수를 확인해.
2. `python3 tools/avi_ops.py plan se-group --name <확인한 이름> --vcpus 1 --memory 2048 --max-se 2` 로 차이를 보여줘.
   VS 가 0개면 `--ha legacy` 도 포함해. VS 가 있으면 ha_mode 는 건드리지 마.
3. 같은 인자로 `apply` 실행 → summary 로 확인 → state/report.md 기록.
4. 배치 클러스터·데이터스토어는 바꾸지 말고, 현재 값과 실제 vCenter 에 존재하는지만 보고해.
