#!/usr/bin/env bash
# Avi 실시간 화면을 백그라운드로 띄우고 데스크톱 브라우저로 연다.
#   ./live.sh        시작(이미 떠 있으면 브라우저만 다시 연다)
#   ./live.sh stop   종료
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p state
PORT="${HOLO_LIVE_PORT:-8088}"
URL="http://127.0.0.1:${PORT}"
PIDF=state/live.pid

if [ "${1:-}" = "stop" ]; then
  [ -f "$PIDF" ] && kill "$(cat "$PIDF")" 2>/dev/null && rm -f "$PIDF" && echo "live 종료" || echo "실행 중 아님"
  exit 0
fi

if ! { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }; then
  PY=$(command -v python3 || command -v python)
  nohup "$PY" tools/live.py > state/live.log 2>&1 &
  echo $! > "$PIDF"
  sleep 2
fi
echo "live: $URL  (로그 state/live.log)"
if command -v cmd.exe >/dev/null 2>&1; then                     # Windows (Git Bash)
  cmd.exe //c start "" "$URL" >/dev/null 2>&1 || true
elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then              # Linux 데스크톱
  (command -v firefox >/dev/null && firefox --new-window "$URL" >/dev/null 2>&1 &) || xdg-open "$URL" >/dev/null 2>&1 || true
fi
