#!/usr/bin/env bash
# holoclaude bootstrap — Holodeck jumpserver (Ubuntu 24.04), sudo 불필요
#   ./bootstrap.sh            Claude Code + 자격증명 + 탐색 + 실시간 화면
#   ./bootstrap.sh --desktop  위 + Avi UI 직접 조작용 브라우저 자동화(uv, Playwright Chromium)
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.local/bin:$PATH"
step() { echo; echo "== $*"; }

step "[1/7] 필수 명령 확인"
command -v python3 >/dev/null || { echo "!! python3 없음 — 관리자 설치 필요" >&2; exit 1; }
if command -v curl >/dev/null; then FETCH="curl -fsSL"; PROBE="curl -sS -o /dev/null --max-time 10"
elif command -v wget >/dev/null; then FETCH="wget -qO-"; PROBE="wget -q -O /dev/null --timeout=10"
else echo "!! curl/wget 둘 다 없음 — 관리자 설치 필요" >&2; exit 1; fi
echo "python3 $(python3 -V | cut -d' ' -f2), 다운로드: ${FETCH%% *}"

step "[2/7] 외부 연결 확인"
$PROBE https://claude.ai 2>/dev/null || { echo "!! claude.ai 연결 실패: 외부 인터넷/프록시를 확인하세요." >&2; exit 1; }
echo "OK"

step "[3/7] Claude Code 설치 (~/.local/bin)"
if command -v claude >/dev/null; then echo "이미 설치됨: $(claude --version 2>/dev/null || echo claude)"
else $FETCH https://claude.ai/install.sh | bash; fi
grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"

step "[4/7] Holodeck 자격증명 (~/.config/holoclaude/creds.env, 권한 600)"
CREDS="$HOME/.config/holoclaude/creds.env"
mkdir -p "$(dirname "$CREDS")"
if [ ! -s "$CREDS" ]; then
  read -r -s -p "Holodeck 공통 비밀번호(접속 정보 페이지의 값): " HP; echo
  ( umask 077
    { echo "# holoclaude credentials — 커밋 금지"
      printf "HOLO_PASS=%s\n" "$HP"   # 값 그대로 저장(따옴표·이스케이프 없음)
      echo "# 개별 값이 다르면 추가: ALB_PASS=...  NSX_WLD01_PASS=...  VC_WLD01_USER=administrator@wld.sso"
    } > "$CREDS" )
  unset HP; echo "저장됨: $CREDS"
else
  echo "기존 파일 사용: $CREDS"
fi

mkdir -p state backup
chmod +x tools/*.py desktop/run.sh live.sh demo/run.sh install.sh

if [ "${1:-}" = "--desktop" ]; then
  step "[5/7] 브라우저 자동화 (uv + Playwright Chromium)"
  command -v uv >/dev/null || { $FETCH https://astral.sh/uv/install.sh | sh; }
  uv run --quiet --with playwright playwright install chromium
  echo "(Chromium 실행 시 라이브러리 누락 오류가 나면 관리자에게 'playwright install-deps chromium' 요청)"
else
  step "[5/7] 브라우저 자동화 건너뜀 (필요 시 ./bootstrap.sh --desktop)"
fi

step "[6/7] Holodeck 탐색 → state/discovery.md"
python3 tools/holo.py discover || true

step "[7/7] Avi 실시간 화면 → http://127.0.0.1:8088"
./live.sh || true

cat <<'EOF'

========================================================
 준비 완료. 새 터미널에서:
   cd ~/holoclaude && source ~/.bashrc
   ./demo/run.sh list            # 시나리오 목록
   ./demo/run.sh 02-dns-ntp      # Claude Code가 DNS/NTP를 바꾸고 실시간 화면에 반영
 처음 claude 실행 시 브라우저로 Claude 로그인이 한 번 필요합니다.
========================================================
EOF
