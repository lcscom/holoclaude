#!/usr/bin/env python3
"""jumpserver 데스크톱 브라우저 자동화 (API로 안 되는 UI 작업 전용).

실행 (uv가 playwright를 사용자 영역에 받아 실행, sudo 불필요):
  ./desktop/run.sh shot https://alb-a.site-a.vcf.lab alb        # state/shots/<시각>-alb.png
  ./desktop/run.sh steps desktop/steps/<작업>.json

- 프로필이 ~/.cache/holoclaude/browser 에 유지되므로 로그인 세션이 다음 실행에도 이어진다.
- DISPLAY가 있으면 데스크톱 화면에 창을 띄워 사용자가 진행을 볼 수 있다(HOLO_HEADLESS=1 이면 숨김).
- 매 단계 후 스크린샷을 state/shots/ 에 남긴다. Claude Code는 이 PNG를 읽어 화면을 확인한다.

steps.json 형식 (배열, 순서대로 실행):
  {"goto": "https://alb-a.site-a.vcf.lab"}
  {"fill": "input[name=username]", "value": "admin"}
  {"fill": "input[type=password]", "secret": "alb"}     # 비밀번호는 creds에서 읽고 출력하지 않음
  {"click": "button[type=submit]"}  또는  {"click_text": "Save"}
  {"press": "Enter"}
  {"wait": 2000}  또는  {"wait_for": "text=Dashboard"}
  {"shot": "after-login"}                               # state/shots/<이름>.png
  {"text": "body"}                                      # 해당 요소 텍스트를 출력(최대 3000자)
"""
import json
import os
import shutil
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from holo import creds_for  # noqa: E402

from playwright.sync_api import sync_playwright  # noqa: E402

PROFILE = Path.home() / ".cache" / "holoclaude" / "browser"
SHOTS = ROOT / "state" / "shots"


def _launch(p):
    PROFILE.mkdir(parents=True, exist_ok=True)
    headless = os.environ.get("HOLO_HEADLESS") == "1" or (os.name != "nt" and not os.environ.get("DISPLAY"))
    # 설치된 Google Chrome이 있으면 그대로 사용(브라우저 다운로드 불필요), 없으면 Playwright Chromium
    win_chrome = [Path(os.environ.get(v, "")) / "Google/Chrome/Application/chrome.exe"
                  for v in ("ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA")]
    has_chrome = shutil.which("google-chrome") or (os.name == "nt" and any(p.exists() for p in win_chrome))
    channel = "chrome" if has_chrome else None
    return p.chromium.launch_persistent_context(
        str(PROFILE), channel=channel, headless=headless, ignore_https_errors=True,
        viewport={"width": 1600, "height": 1000}, locale="ko-KR",
    )


def _shot(page, name):
    SHOTS.mkdir(parents=True, exist_ok=True)
    path = SHOTS / f"{datetime.now().strftime('%H%M%S')}-{name}.png"
    page.screenshot(path=str(path), full_page=False)
    print(f"[shot] {path}")
    return path


def run_steps(steps):
    with sync_playwright() as p:
        ctx = _launch(p)
        page = ctx.pages[0] if ctx.pages else ctx.new_page()
        try:
            for i, s in enumerate(steps, 1):
                label = next(iter(s))
                print(f"[{i}/{len(steps)}] {label}: {s[label] if label != 'secret' else '***'}")
                if "goto" in s:
                    page.goto(s["goto"], wait_until="domcontentloaded", timeout=60000)
                elif "fill" in s:
                    val = creds_for(s["secret"])[1] if "secret" in s else s.get("value", "")
                    page.fill(s["fill"], val, timeout=30000)
                elif "click" in s:
                    page.click(s["click"], timeout=30000)
                elif "click_text" in s:
                    page.get_by_text(s["click_text"], exact=s.get("exact", False)).first.click(timeout=30000)
                elif "press" in s:
                    page.keyboard.press(s["press"])
                elif "wait" in s:
                    page.wait_for_timeout(int(s["wait"]))
                elif "wait_for" in s:
                    page.wait_for_selector(s["wait_for"], timeout=int(s.get("timeout", 60000)))
                elif "shot" in s:
                    _shot(page, s["shot"])
                elif "text" in s:
                    print(page.inner_text(s["text"], timeout=30000)[:3000])
                else:
                    raise ValueError(f"알 수 없는 단계: {s}")
        except Exception as e:  # noqa: BLE001
            _shot(page, "error")
            print(f"[error] {e}")
            sys.exit(1)
        finally:
            _shot(page, "final")
            ctx.close()


def main(argv):
    if len(argv) >= 3 and argv[0] == "shot":
        run_steps([{"goto": argv[1]}, {"wait": 3000}, {"shot": argv[2]}])
    elif len(argv) == 2 and argv[0] == "steps":
        run_steps(json.loads(Path(argv[1]).read_text(encoding="utf-8")))
    else:
        print(__doc__)
        sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1:])
