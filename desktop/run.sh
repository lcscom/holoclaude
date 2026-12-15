#!/usr/bin/env bash
# Playwright 브라우저 도구 실행기 (uv 사용, sudo 불필요)
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
export PATH="$HOME/.local/bin:$PATH"
command -v uv >/dev/null 2>&1 || { echo "uv 없음: ./bootstrap.sh --desktop 을 먼저 실행하세요." >&2; exit 1; }
exec uv run --quiet --with playwright python3 "$DIR/browser.py" "$@"
