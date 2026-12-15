# holoclaude — Windows jump VM 설치 (Holodeck NIC + 관리망 NIC 2개 구성)
#
# 관리자 PowerShell에서 한 줄:
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/lcscom/holoclaude/main/win/setup.ps1 | iex
#
# 하는 일
#   1. 네트워크: Holodeck NIC(10.1.10.x)은 /25 + 10.1.0.0/20 경로만, 인터넷은 관리망 NIC, *.vcf.lab DNS는 10.1.10.129
#   2. 패키지: Git(Git Bash), Python 3, Node.js LTS, Google Chrome, uv  (winget, 없으면 직접 다운로드)
#   3. Claude Code + Playwright MCP(Claude Code가 Chrome을 직접 조작)
#   4. 저장소(~\holoclaude), 자격증명, 탐색, 실시간 화면
# 다시 실행해도 안전하다(이미 된 단계는 건너뜀).

$ErrorActionPreference = 'Continue'   # PS 5.1: 외부 프로그램 stderr를 오류로 보고 중단하지 않도록
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$HoloPrefix   = '10.1.10.'        # Holodeck NIC 식별용
$HoloGw       = '10.1.10.129'     # holorouter
$HoloDns      = '10.1.10.129'
$HoloRoutes   = @('10.1.0.0/20')  # Holodeck 대역 (VKS 등 추가 대역이 있으면 여기에)
$HoloPrefixLen = 25
$Repo         = 'https://github.com/lcscom/holoclaude.git'
$Dest         = Join-Path $env:USERPROFILE 'holoclaude'

function Step($m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  OK  $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  !!  $m" -ForegroundColor Yellow }
function Have($c) { [bool](Get-Command $c -ErrorAction SilentlyContinue) }
function Refresh-Path {
  $m = [Environment]::GetEnvironmentVariable('Path','Machine'); $u = [Environment]::GetEnvironmentVariable('Path','User')
  $env:Path = "$m;$u;$env:USERPROFILE\.local\bin"
}
function Download($url, $file) { Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing }

# ------------------------------------------------------------------ 0. 관리자 확인
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host '관리자 PowerShell에서 실행하세요 (시작 → PowerShell 우클릭 → 관리자 권한으로 실행).' -ForegroundColor Red; return }
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------ 1. 네트워크
Step '[1/8] 네트워크 (Holodeck NIC / 관리망 NIC)'
$ips  = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
$holo = $ips | Where-Object { $_.IPAddress -like "$HoloPrefix*" } | Select-Object -First 1
$defIdx = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object { -not $holo -or $_.InterfaceIndex -ne $holo.InterfaceIndex } | Sort-Object RouteMetric | Select-Object -First 1 -ExpandProperty InterfaceIndex
$mgmt = $ips | Where-Object { $_.InterfaceIndex -eq $defIdx } | Select-Object -First 1
if (-not $mgmt) { $mgmt = $ips | Where-Object { (-not $holo -or $_.InterfaceIndex -ne $holo.InterfaceIndex) -and $_.IPAddress -like '192.168.*' } | Select-Object -First 1 }
if (-not $holo) { Warn "Holodeck NIC($HoloPrefix*)를 찾지 못했습니다. 네트워크 단계를 건너뜁니다." }
else {
  Write-Host "  Holodeck NIC: $($holo.InterfaceAlias) $($holo.IPAddress)/$($holo.PrefixLength)"
  if ($mgmt) { Write-Host "  관리망 NIC : $($mgmt.InterfaceAlias) $($mgmt.IPAddress)/$($mgmt.PrefixLength)" }

  if ($holo.PrefixLength -ne $HoloPrefixLen) {
    try {
      Set-NetIPAddress -InterfaceIndex $holo.InterfaceIndex -IPAddress $holo.IPAddress -PrefixLength $HoloPrefixLen -ErrorAction Stop
      Ok "Holodeck NIC 마스크 /$($holo.PrefixLength) → /$HoloPrefixLen"
    } catch { Warn "마스크 변경 실패($($_.Exception.Message)) — NIC 속성에서 255.255.255.128 로 직접 바꾸세요." }
  }
  # Holodeck NIC의 기본 게이트웨이 제거 (인터넷은 관리망으로)
  if ($mgmt -and (Get-NetRoute -InterfaceIndex $mgmt.InterfaceIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)) {
    foreach ($store in 'ActiveStore','PersistentStore') {   # 영구 저장소까지 지워야 재부팅 후 다시 생기지 않음
      Get-NetRoute -InterfaceIndex $holo.InterfaceIndex -DestinationPrefix '0.0.0.0/0' -PolicyStore $store -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    }
    Ok 'Holodeck NIC 기본 게이트웨이 제거 (기본 경로는 관리망 NIC)'
  } elseif ($mgmt) { Warn "관리망 NIC($($mgmt.InterfaceAlias))에 기본 게이트웨이가 없습니다. 인터넷이 안 될 수 있습니다." }
  foreach ($r in $HoloRoutes) {
    foreach ($store in 'ActiveStore','PersistentStore') {    # 지금 적용 + 재부팅 후에도 유지
      if (-not (Get-NetRoute -DestinationPrefix $r -InterfaceIndex $holo.InterfaceIndex -PolicyStore $store -ErrorAction SilentlyContinue)) {
        New-NetRoute -DestinationPrefix $r -InterfaceIndex $holo.InterfaceIndex -NextHop $HoloGw -RouteMetric 10 -PolicyStore $store -ErrorAction SilentlyContinue | Out-Null
      }
    }
    if (-not (Get-NetRoute -DestinationPrefix $r -InterfaceIndex $holo.InterfaceIndex -ErrorAction SilentlyContinue)) { Warn "경로 $r 추가 실패" }
    Ok "경로 $r → $HoloGw ($($holo.InterfaceAlias), 영구)"
  }
  # *.vcf.lab 은 holorouter DNS로, 나머지는 관리망 DNS로
  if (-not (Get-DnsClientNrptRule | Where-Object { $_.Namespace -contains '.vcf.lab' })) {
    Add-DnsClientNrptRule -Namespace '.vcf.lab' -NameServers $HoloDns | Out-Null
  }
  Ok "DNS: *.vcf.lab → $HoloDns (NRPT)"
  if ($mgmt) { Set-NetIPInterface -InterfaceIndex $mgmt.InterfaceIndex -InterfaceMetric 10 -ErrorAction SilentlyContinue }
  Set-NetIPInterface -InterfaceIndex $holo.InterfaceIndex -InterfaceMetric 50 -ErrorAction SilentlyContinue
  Clear-DnsClientCache
}
$lab = $null; try { $lab = (Resolve-DnsName alb-a.site-a.vcf.lab -Type A -ErrorAction Stop | Where-Object IPAddress | Select-Object -First 1).IPAddress } catch {}
if ($lab) { Ok "alb-a.site-a.vcf.lab → $lab" } else { Warn 'alb-a.site-a.vcf.lab 이름 조회 실패' }
if ((Test-NetConnection 10.1.1.90 -Port 443 -WarningAction SilentlyContinue).TcpTestSucceeded) { Ok 'Avi 10.1.1.90:443 연결' } else { Warn 'Avi 10.1.1.90:443 연결 실패' }
try { Invoke-WebRequest https://claude.ai -UseBasicParsing -Method Head -TimeoutSec 10 | Out-Null; Ok '인터넷(claude.ai)' }
catch { if ($_.Exception.Response) { Ok '인터넷(claude.ai)' } else { Warn "인터넷 연결 실패: $($_.Exception.Message)"; Warn '관리망 NIC의 게이트웨이·DNS를 확인한 뒤 다시 실행하세요.'; return } }

# ------------------------------------------------------------------ 2. 패키지
Step '[2/8] 패키지: Git, Python, Node.js, Chrome'
$winget = Have 'winget'
function Install-Pkg($name, $test, $wingetId, [scriptblock]$fallback) {
  Refresh-Path
  if (& $test) { Ok "$name (이미 설치됨)"; return }
  if ($winget) {
    winget install --id $wingetId -e --silent --accept-package-agreements --accept-source-agreements --scope machine 2>&1 | Out-Null
    Refresh-Path
  }
  if (-not (& $test)) { Write-Host "  $name 직접 다운로드 설치…"; & $fallback; Refresh-Path }
  if (& $test) { Ok $name } else { Warn "$name 설치 실패 — 수동 설치 필요" }
}
$tmp = Join-Path $env:TEMP 'holoclaude-setup'; New-Item -ItemType Directory -Force $tmp | Out-Null

Install-Pkg 'Git for Windows' { Test-Path 'C:\Program Files\Git\bin\bash.exe' } 'Git.Git' {
  $rel = Invoke-RestMethod https://api.github.com/repos/git-for-windows/git/releases/latest -UseBasicParsing
  $a = $rel.assets | Where-Object { $_.name -match '^Git-.*-64-bit\.exe$' } | Select-Object -First 1
  Download $a.browser_download_url "$tmp\git.exe"
  Start-Process "$tmp\git.exe" -ArgumentList '/VERYSILENT','/NORESTART','/SP-' -Wait
}
Install-Pkg 'Python 3' { (Have 'py') -or ((Have 'python') -and ((& python -V 2>&1) -match 'Python 3')) } 'Python.Python.3.12' {
  Download 'https://www.python.org/ftp/python/3.12.8/python-3.12.8-amd64.exe' "$tmp\python.exe"
  Start-Process "$tmp\python.exe" -ArgumentList '/quiet','InstallAllUsers=1','PrependPath=1','Include_launcher=1' -Wait
}
Install-Pkg 'Node.js LTS' { Have 'node' } 'OpenJS.NodeJS.LTS' {
  $lts = (Invoke-RestMethod https://nodejs.org/dist/index.json -UseBasicParsing | Where-Object { $_.lts } | Select-Object -First 1).version
  Download "https://nodejs.org/dist/$lts/node-$lts-x64.msi" "$tmp\node.msi"
  Start-Process msiexec.exe -ArgumentList '/i',"$tmp\node.msi",'/qn','/norestart' -Wait
}
$chromeExe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
Install-Pkg 'Google Chrome' { [bool]($chromeExe | Where-Object { Test-Path $_ }) } 'Google.Chrome' {
  Download 'https://dl.google.com/chrome/install/googlechromestandaloneenterprise64.msi' "$tmp\chrome.msi"
  Start-Process msiexec.exe -ArgumentList '/i',"$tmp\chrome.msi",'/qn','/norestart' -Wait
}
$Chrome = $chromeExe | Where-Object { Test-Path $_ } | Select-Object -First 1

# Python 실행 파일 (Microsoft Store 별칭이 아닌 실제 python)
$PyExe = $null
if (Have 'py') { $PyExe = (& py -3 -c "import sys;print(sys.executable)" 2>$null) }
if (-not $PyExe) { $PyExe = (Get-Command python -ErrorAction SilentlyContinue | Where-Object { $_.Source -notlike '*WindowsApps*' } | Select-Object -First 1).Source }
if ($PyExe) { Ok "python: $PyExe" } else { Warn 'python 실행 파일을 찾지 못했습니다.' }

# ------------------------------------------------------------------ 3. uv, Claude Code
Step '[3/8] uv, Claude Code'
# 설치 스크립트는 별도 프로세스에서 (스크립트 안의 exit 가 이 창을 닫지 않도록)
if (-not (Have 'uv')) { powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://astral.sh/uv/install.ps1 | iex"; Refresh-Path }
if (Have 'uv') { Ok "uv $((uv --version) -replace 'uv ','')" }
if (-not (Have 'claude')) { powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://claude.ai/install.ps1 | iex"; Refresh-Path }
$userPath = [Environment]::GetEnvironmentVariable('Path','User')
foreach ($p in @("$env:USERPROFILE\.local\bin")) {
  if ($userPath -notlike "*$p*") { $userPath = "$userPath;$p"; [Environment]::SetEnvironmentVariable('Path', $userPath, 'User') }
}
Refresh-Path
if (Have 'claude') { Ok "claude $(claude --version)" } else { Warn 'Claude Code 설치 확인 실패 — 새 PowerShell에서 claude --version 확인' }

# python3 명령 (저장소 스크립트·CLAUDE.md 명령이 python3 기준): python.exe 옆에 python3.exe 복사
if ($PyExe) {
  $py3 = Join-Path (Split-Path $PyExe) 'python3.exe'
  if (-not (Test-Path $py3)) { Copy-Item $PyExe $py3 }
  $env:Path = "$(Split-Path $PyExe);$env:Path"
}
[Environment]::SetEnvironmentVariable('PYTHONUTF8', '1', 'User'); $env:PYTHONUTF8 = '1'
if (Test-Path 'C:\Program Files\Git\bin\bash.exe') {
  [Environment]::SetEnvironmentVariable('CLAUDE_CODE_GIT_BASH_PATH', 'C:\Program Files\Git\bin\bash.exe', 'User')
}
if ($PyExe) { Ok "python3 → $py3, PYTHONUTF8=1, CLAUDE_CODE_GIT_BASH_PATH" } else { Warn "python3 설정 건너뜀(python 없음)" }

# ------------------------------------------------------------------ 4. 저장소
Step "[4/8] 저장소 → $Dest"
Refresh-Path
if (-not (Have 'git')) { Write-Host 'git 이 없습니다. Git for Windows 설치를 확인하세요.' -ForegroundColor Red; return }
if (Test-Path "$Dest\.git") { git -C $Dest pull --ff-only 2>&1 | Out-Host } else { git clone $Repo $Dest 2>&1 | Out-Host }
if (-not (Test-Path "$Dest\tools\holo.py")) { Write-Host "저장소 받기 실패: $Dest" -ForegroundColor Red; return }
New-Item -ItemType Directory -Force "$Dest\state","$Dest\backup" | Out-Null
# 관리자 창에서 만든 폴더는 소유자가 Administrators → 일반 Git Bash의 git이 거부하지 않도록
$safe = ($Dest -replace '\\','/')
if (-not ((git config --global --get-all safe.directory) -contains $safe)) { git config --global --add safe.directory $safe }
Ok 'holoclaude 준비'

# ------------------------------------------------------------------ 5. 자격증명
Step '[5/8] Holodeck 자격증명 (~\.config\holoclaude\creds.env)'
$credDir = Join-Path $env:USERPROFILE '.config\holoclaude'; $cred = Join-Path $credDir 'creds.env'
New-Item -ItemType Directory -Force $credDir | Out-Null
if (-not (Test-Path $cred) -or (Get-Item $cred).Length -eq 0) {
  $sec = Read-Host 'Holodeck 공통 비밀번호(접속 정보 페이지의 값)' -AsSecureString
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
  $txt = "# holoclaude credentials — 커밋 금지`nHOLO_PASS=$plain`n# 개별 값: ALB_PASS=...  VC_WLD01_USER=administrator@wld.sso`n"
  [IO.File]::WriteAllText($cred, $txt, (New-Object Text.UTF8Encoding $false)); $plain = $null
  icacls $cred /inheritance:r /grant:r "$($env:USERDOMAIN)\$($env:USERNAME):(R,W)" | Out-Null
  Ok "저장됨 (본인만 읽기): $cred"
} else { Ok "기존 파일 사용: $cred" }

# ------------------------------------------------------------------ 6. Playwright MCP
Step '[6/8] Claude Code → Chrome 직접 조작 (Playwright MCP)'
$mcpProfile = Join-Path $env:LOCALAPPDATA 'holoclaude\mcp-browser'
if ((Have 'claude') -and (Have 'npx')) {
  & npx.cmd -y '@playwright/mcp@latest' --help *> $null   # 패키지 미리 받기(첫 실행 지연 방지)
  claude mcp remove --scope user playwright *> $null
  # --% : 이후 인자를 그대로 전달(PS 5.1이 '--'를 빼먹는 문제 회피). %LOCALAPPDATA% 는 여기서 확장된다.
  # --browser chrome : 설치된 Google Chrome(표준 경로)을 사용
  claude --% mcp add --scope user --transport stdio playwright -- cmd /c npx -y @playwright/mcp@latest --browser chrome --ignore-https-errors --user-data-dir "%LOCALAPPDATA%\holoclaude\mcp-browser"
  if ($LASTEXITCODE -eq 0) { Ok '등록됨: playwright (claude mcp list 로 확인)' } else { Warn 'MCP 등록 실패' }
} else { Warn 'claude 또는 npx가 없어 MCP 등록을 건너뜀' }

# ------------------------------------------------------------------ 7. 환경 기록
Step '[7/8] 설치 환경 기록 → state\environment.md'
$envmd = @(
  "# 설치 환경 ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))",
  "- OS: Windows $([Environment]::OSVersion.Version) / host $env:COMPUTERNAME",
  "- Holodeck NIC: $($holo.InterfaceAlias) $($holo.IPAddress)/$HoloPrefixLen, 경로 $($HoloRoutes -join ',') via $HoloGw, *.vcf.lab DNS $HoloDns(NRPT)",
  "- 관리망 NIC: $($mgmt.InterfaceAlias) $($mgmt.IPAddress) (기본 경로·인터넷)",
  "- admin: 가능 (관리자 PowerShell로 설치). Claude Code 셸은 Git Bash(없으면 PowerShell), python3 → $py3",
  "- browser: $Chrome",
  "- node: $(node -v 2>$null) / uv: $(uv --version 2>$null) / claude: $(claude --version 2>$null)",
  "- playwright MCP: $(if ((claude mcp list 2>$null) -match 'playwright') {'등록됨'} else {'미등록'}) (Chrome 프로필 $mcpProfile)"
)
[IO.File]::WriteAllLines("$Dest\state\environment.md", $envmd, (New-Object Text.UTF8Encoding $false))
Ok 'environment.md'

# ------------------------------------------------------------------ 8. 탐색·실시간 화면
Step '[8/8] Holodeck 탐색 + 실시간 화면'
Push-Location $Dest
if ($PyExe) {
  & $PyExe tools\holo.py discover
  if (-not (Get-NetTCPConnection -LocalPort 8088 -State Listen -ErrorAction SilentlyContinue)) {
    $pyw = Join-Path (Split-Path $PyExe) 'pythonw.exe'; if (-not (Test-Path $pyw)) { $pyw = $PyExe }
    Start-Process -FilePath $pyw -ArgumentList 'tools\live.py' -WorkingDirectory $Dest `
      -RedirectStandardOutput "$Dest\state\live.log" -RedirectStandardError "$Dest\state\live.err"
    Start-Sleep 2
  }
  Start-Process explorer.exe 'http://127.0.0.1:8088'   # 관리자 권한이 아닌 기본 브라우저로 열기
}
Pop-Location

Write-Host ''
Write-Host '========================================================' -ForegroundColor Cyan
Write-Host ' 준비 완료. 새 창에서 "Git Bash" 를 열고:'
Write-Host '   cd ~/holoclaude'
Write-Host '   ./demo/run.sh list'
Write-Host '   ./demo/run.sh 02-dns-ntp --auto'
Write-Host ' 또는 PowerShell:  cd ~\holoclaude ; claude'
Write-Host ' 처음 claude 실행 시 브라우저로 Claude 로그인이 한 번 필요합니다.'
Write-Host '========================================================' -ForegroundColor Cyan
