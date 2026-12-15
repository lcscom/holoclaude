#!/usr/bin/env bash
# holoclaude 원라인 설치 — 아무것도 없는 Ubuntu 24.04 데스크톱용
# (sudo가 되면 Chrome·Node.js 등 전부 설치, 안 되면 사용자 영역만)
#   wget -qO- https://raw.githubusercontent.com/lcscom/holoclaude/main/install.sh | bash
#   wget -qO- https://raw.githubusercontent.com/lcscom/holoclaude/main/install.sh | bash -s -- --desktop
set -euo pipefail
DEST="${HOLOCLAUDE_DIR:-$HOME/holoclaude}"
TARBALL="https://github.com/lcscom/holoclaude/archive/refs/heads/main.tar.gz"

echo "== holoclaude 받기 → $DEST"
mkdir -p "$DEST"
if command -v wget >/dev/null; then wget -qO- "$TARBALL"; else curl -fsSL "$TARBALL"; fi \
  | tar xz -C "$DEST" --strip-components=1        # state/ backup/ 은 보존됨

# 파이프로 실행돼도 비밀번호 입력을 받을 수 있게 터미널에 연결
exec bash "$DEST/bootstrap.sh" "$@" < /dev/tty
