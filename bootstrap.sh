#!/usr/bin/env bash
# holoclaude bootstrap — Holodeck jumpserver (Ubuntu 24.04 데스크톱)
#   sudo 가능: 기본 패키지·Node.js·Chrome(Chromium)·uv·Playwright MCP까지 모두 설치
#   sudo 불가: 사용자 영역(~/.local)에 설치 가능한 것만 설치하고 나머지는 안내
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.local/bin:$PATH"
step() { echo; echo "== $*"; }
have() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------------------ sudo
step "[1/9] 관리자 권한 확인"
ROOT=0; [ "$(id -u)" -eq 0 ] && ROOT=1
SUDO=""
if [ $ROOT -eq 1 ]; then CAN_ADMIN=1
elif have sudo && sudo -n true 2>/dev/null; then SUDO="sudo"; CAN_ADMIN=1
elif have sudo && { echo "패키지 설치에 sudo 비밀번호가 필요합니다(모르면 Enter 3번 → 사용자 영역 설치로 진행)."; sudo -v 2>/dev/null; }; then SUDO="sudo"; CAN_ADMIN=1
else CAN_ADMIN=0; fi

if [ $CAN_ADMIN -eq 1 ]; then
  echo "관리자 권한 있음 → 필요한 패키지를 모두 설치합니다."
  SUDOERS=/etc/sudoers.d/90-holoclaude
  if [ $ROOT -eq 0 ] && ! sudo -n test -f "$SUDOERS" 2>/dev/null; then
    read -r -p "Claude Code가 이후에도 비밀번호 없이 패키지를 설치하도록 허용할까요? (랩 전용) [Y/n] " A
    if [[ ! "${A:-Y}" =~ ^[Nn] ]]; then
      echo "$USER ALL=(ALL) NOPASSWD:ALL" | sudo tee "$SUDOERS.tmp" >/dev/null
      if sudo visudo -cf "$SUDOERS.tmp" >/dev/null; then sudo install -m 440 "$SUDOERS.tmp" "$SUDOERS"; echo "설정됨: $SUDOERS"
      else echo "!! sudoers 검증 실패 — 적용하지 않음"; fi
      sudo rm -f "$SUDOERS.tmp"
    fi
  fi
else
  echo "관리자 권한 없음 → 사용자 영역 설치만 진행합니다."
fi

# ------------------------------------------------------------------ apt
step "[2/9] 기본 패키지"
PKGS="git curl wget ca-certificates jq unzip openssl python3 python3-venv python3-pip dnsutils net-tools iputils-ping nodejs npm"
if [ $CAN_ADMIN -eq 1 ]; then
  export DEBIAN_FRONTEND=noninteractive
  $SUDO apt-get update -y -qq
  # shellcheck disable=SC2086
  $SUDO apt-get install -y -qq $PKGS
else
  for c in python3 wget; do have $c || { echo "!! $c 없음 — 관리자 설치 필요" >&2; exit 1; }; done
  echo "(건너뜀) 관리자 권한이 없어 apt 설치 불가: $PKGS"
fi
if have curl; then FETCH="curl -fsSL"; else FETCH="wget -qO-"; fi

step "[3/9] 외부 연결 확인"
$FETCH https://claude.ai >/dev/null 2>&1 || { echo "!! claude.ai 연결 실패: 외부 인터넷/프록시를 확인하세요." >&2; exit 1; }
echo OK

# ------------------------------------------------------------------ Claude Code / uv
step "[4/9] Claude Code"
have claude || $FETCH https://claude.ai/install.sh | bash
grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
claude --version 2>/dev/null || true

step "[5/9] uv (Python 도구 실행기)"
have uv || $FETCH https://astral.sh/uv/install.sh | sh
uv --version

# ------------------------------------------------------------------ browser
step "[6/9] 브라우저 (Chrome / Chromium)"
BROWSER_BIN=""; CHROMIUM=""
for b in google-chrome google-chrome-stable chromium chromium-browser; do
  if have "$b"; then BROWSER_BIN="$(command -v "$b")"; break; fi
done
if [ -z "$BROWSER_BIN" ] && [ $CAN_ADMIN -eq 1 ] && [ "$(dpkg --print-architecture)" = "amd64" ]; then
  echo "Google Chrome(Chromium 기반) 설치 중…"
  TMPD=$(mktemp -d)
  if $FETCH https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb > "$TMPD/chrome.deb" \
     && $SUDO apt-get install -y -qq "$TMPD/chrome.deb"; then
    BROWSER_BIN="$(command -v google-chrome || true)"
  fi
  rm -rf "$TMPD"
fi
if [ -n "$BROWSER_BIN" ]; then
  echo "사용: $BROWSER_BIN ($("$BROWSER_BIN" --version 2>/dev/null || true))"
  MCP_BROWSER=(--browser chrome)
else
  echo "시스템 브라우저 없음 → Playwright Chromium 설치"
  if [ $CAN_ADMIN -eq 1 ]; then uv run --quiet --with playwright playwright install --with-deps chromium
  else uv run --quiet --with playwright playwright install chromium; fi
  CHROMIUM=$(ls -d "$HOME"/.cache/ms-playwright/chromium-*/chrome-linux*/chrome 2>/dev/null | tail -1 || true)
  echo "사용: ${CHROMIUM:-설치 실패}"
  MCP_BROWSER=(--executable-path "$CHROMIUM")
fi

# ------------------------------------------------------------------ Playwright MCP
step "[7/9] Claude Code 브라우저 제어 (Playwright MCP)"
if have npx && have claude; then
  claude mcp remove playwright --scope user >/dev/null 2>&1 || true
  claude mcp add --scope user --transport stdio playwright -- npx -y @playwright/mcp@latest \
    "${MCP_BROWSER[@]}" --ignore-https-errors --user-data-dir "$HOME/.cache/holoclaude/mcp-browser" \
    && echo "등록됨: playwright  (확인: claude mcp list)" \
    || echo "!! MCP 등록 실패 — 수동: claude mcp add --scope user --transport stdio playwright -- npx -y @playwright/mcp@latest ${MCP_BROWSER[*]} --ignore-https-errors"
else
  echo "(건너뜀) Node.js(npx) 없음 — 관리자 권한으로 다시 실행하면 등록됩니다. desktop/run.sh 는 그대로 사용 가능."
fi

# ------------------------------------------------------------------ creds
step "[8/9] Holodeck 자격증명 (~/.config/holoclaude/creds.env, 권한 600)"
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
chmod +x tools/*.py desktop/run.sh live.sh demo/run.sh install.sh tests/*.py

# 설치 결과 기록 — Claude Code가 이 파일로 환경을 파악한다
{
  echo "# 설치 환경 ($(date '+%F %T'))"
  echo "- host: $(hostname) / $(hostname -I 2>/dev/null | awk '{print $1}')"
  echo "- admin: $( [ $CAN_ADMIN -eq 1 ] && echo "가능${SUDO:+ (sudo)}$( [ -f /etc/sudoers.d/90-holoclaude ] && echo ', NOPASSWD')" || echo 불가)"
  echo "- browser: ${BROWSER_BIN:-${CHROMIUM:-없음}}"
  echo "- node: $(node -v 2>/dev/null || echo 없음) / uv: $(uv --version 2>/dev/null || echo 없음) / claude: $(claude --version 2>/dev/null || echo 없음)"
  echo "- playwright MCP: $(claude mcp list 2>/dev/null | grep -q '^playwright' && echo 등록됨 || echo 미등록)"
} > state/environment.md
cat state/environment.md

step "[9/9] Holodeck 탐색 + 실시간 화면"
python3 tools/holo.py discover || true
./live.sh || true

cat <<'EOF'

========================================================
 준비 완료. 새 터미널에서:
   cd ~/holoclaude && source ~/.bashrc
   ./demo/run.sh list
   ./demo/run.sh 02-dns-ntp --auto
 처음 claude 실행 시 브라우저로 Claude 로그인이 한 번 필요합니다.
========================================================
EOF
