#!/usr/bin/env bash
# Claude Code 시나리오 실행기
#   ./demo/run.sh list                 시나리오 목록
#   ./demo/run.sh 02-dns-ntp           대화형 실행 — 변경(apply) 직전에 Claude Code가 승인을 묻는다
#   ./demo/run.sh 02-dns-ntp --auto    시연용 — avi_ops apply 까지 묻지 않고 바로 실행
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
S=demo/scenarios

if [ "${1:-list}" = "list" ]; then
  for f in "$S"/*.md; do printf "  %-14s %s\n" "$(basename "$f" .md)" "$(head -1 "$f")"; done
  exit 0
fi
F="$S/$1.md"; [ -f "$F" ] || F="$(ls "$S"/"$1"*.md 2>/dev/null | head -1)"
[ -f "$F" ] || { echo "시나리오 없음: $1 (./demo/run.sh list)"; exit 1; }

./live.sh >/dev/null 2>&1 || true        # 실시간 화면 보장

ARGS=()
if [ "${2:-}" = "--auto" ]; then
  ARGS+=(--allowedTools "Bash(python3 tools/avi_ops.py apply:*)")
  echo ">> --auto: avi_ops apply 를 승인 없이 실행합니다 (다른 변경은 여전히 승인 필요)"
fi
echo ">> 시나리오: $(basename "$F" .md)"
exec claude "$(cat "$F")" "${ARGS[@]}"   # 프롬프트를 먼저: --allowedTools 가변 인자에 먹히지 않게
