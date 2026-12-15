# holoclaude - Windows jump VM setup (Holodeck NIC + management NIC)
#
# Run in an elevated (Administrator) Windows PowerShell - one line:
#   [Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://raw.githubusercontent.com/lcscom/holoclaude/main/win/setup.ps1 | iex
#
# Steps
#   1. Network CHECK only (no IP/route/DNS change): name lookup, Avi 443, internet. Prints fix commands if needed.
#      To auto-apply fixes:  $env:HOLO_FIX_NET='1'  then run this script.
#   2. Korean font (D2Coding) for console / Git Bash / Chrome - English Windows Server shows Hangul as boxes without it.
#   3. Packages: Git (Git Bash), Python 3 (+python3.exe), Node.js LTS, Google Chrome  (winget, else direct download)
#   4. uv, Claude Code
#   5. Repository (~\holoclaude), credentials
#   6. Playwright MCP (Claude Code drives Chrome)
#   7-8. Environment record, discovery, live view
# Safe to re-run: finished steps are skipped.
# Console messages are English on purpose (default console font on English Windows has no Hangul glyphs).

$ErrorActionPreference = 'Continue'   # PS 5.1: do not abort on native stderr output
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$HoloPrefix = '10.1.10.'        # identifies the Holodeck NIC
$HoloGw     = '10.1.10.129'     # holorouter
$HoloDns    = '10.1.10.129'
$HoloRoutes = @('10.1.0.0/20')  # Holodeck range
$Repo       = 'https://github.com/lcscom/holoclaude.git'
$Dest       = Join-Path $env:USERPROFILE 'holoclaude'
$FontUrl    = 'https://github.com/naver/d2codingfont/releases/download/VER1.3.2/D2Coding-Ver1.3.2-20180524.zip'

function Step($m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  OK  $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  !!  $m" -ForegroundColor Yellow }
function Have($c) { [bool](Get-Command $c -ErrorAction SilentlyContinue) }
function Refresh-Path {
  $m = [Environment]::GetEnvironmentVariable('Path','Machine'); $u = [Environment]::GetEnvironmentVariable('Path','User')
  $env:Path = "$m;$u;$env:USERPROFILE\.local\bin"
}
function Download($url, $file) { Invoke-WebRequest -Uri $url -OutFile $file -UseBasicParsing }

# ------------------------------------------------------------------ 0. admin check
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host 'Run this in an elevated PowerShell (right-click PowerShell > Run as administrator).' -ForegroundColor Red; return }
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force -ErrorAction SilentlyContinue
$tmp = Join-Path $env:TEMP 'holoclaude-setup'; New-Item -ItemType Directory -Force $tmp | Out-Null

# ------------------------------------------------------------------ 1. network (check only)
Step '[1/8] Network check (no settings are changed)'
$FixNet = ($env:HOLO_FIX_NET -eq '1')
$ips  = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
$holo = $ips | Where-Object { $_.IPAddress -like "$HoloPrefix*" } | Select-Object -First 1
$defIdx = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object { -not $holo -or $_.InterfaceIndex -ne $holo.InterfaceIndex } | Sort-Object RouteMetric | Select-Object -First 1 -ExpandProperty InterfaceIndex
$mgmt = $ips | Where-Object { $_.InterfaceIndex -eq $defIdx } | Select-Object -First 1
if (-not $mgmt) { $mgmt = $ips | Where-Object { (-not $holo -or $_.InterfaceIndex -ne $holo.InterfaceIndex) -and $_.IPAddress -like '192.168.*' } | Select-Object -First 1 }
if ($holo) { Write-Host "  Holodeck NIC : $($holo.InterfaceAlias) $($holo.IPAddress)/$($holo.PrefixLength)" } else { Warn "Holodeck NIC ($HoloPrefix*) not found" }
if ($mgmt) { Write-Host "  Mgmt NIC     : $($mgmt.InterfaceAlias) $($mgmt.IPAddress)/$($mgmt.PrefixLength)" }
Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "  Default route: $($_.InterfaceAlias) via $($_.NextHop) (metric $($_.RouteMetric))" }

function Test-Net {
  $r = [ordered]@{}
  $r.LabDns = $null; try { $r.LabDns = (Resolve-DnsName alb-a.site-a.vcf.lab -Type A -ErrorAction Stop | Where-Object IPAddress | Select-Object -First 1).IPAddress } catch {}
  $r.Avi = (Test-NetConnection 10.1.1.90 -Port 443 -WarningAction SilentlyContinue -InformationLevel Quiet)
  $r.Net = $false
  try { Invoke-WebRequest https://claude.ai -UseBasicParsing -Method Head -TimeoutSec 10 | Out-Null; $r.Net = $true } catch { if ($_.Exception.Response) { $r.Net = $true } }
  return $r
}
$t = Test-Net
if ($t.LabDns) { Ok "DNS alb-a.site-a.vcf.lab -> $($t.LabDns)" } else { Warn 'DNS lookup of alb-a.site-a.vcf.lab failed' }
if ($t.Avi)    { Ok 'Avi 10.1.1.90:443 reachable' }               else { Warn 'Avi 10.1.1.90:443 NOT reachable' }
if ($t.Net)    { Ok 'Internet (claude.ai) reachable' }            else { Warn 'Internet (claude.ai) NOT reachable' }

if ($holo -and -not ($t.LabDns -and $t.Avi -and $t.Net)) {
  $hi = $holo.InterfaceIndex
  $fix = @()
  if (-not $t.LabDns) { $fix += "Add-DnsClientNrptRule -Namespace '.vcf.lab' -NameServers $HoloDns" }
  if (-not $t.Avi -and -not (Get-NetRoute -DestinationPrefix $HoloRoutes[0] -InterfaceIndex $hi -ErrorAction SilentlyContinue)) {
    foreach ($r in $HoloRoutes) {   # route -p : active now and persistent across reboot
      $net, $len = $r.Split('/'); $bits = ('1' * [int]$len).PadRight(32, '0'); $mask = (0..3 | ForEach-Object { [Convert]::ToInt32($bits.Substring($_ * 8, 8), 2) }) -join '.'
      $fix += "route -p add $net mask $mask $HoloGw if $hi metric 10"
    }
  }
  if (-not $t.Net -and $mgmt -and (Get-NetRoute -InterfaceIndex $hi -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)) {
    $fix += "Remove-NetRoute -InterfaceIndex $hi -DestinationPrefix 0.0.0.0/0 -Confirm:`$false"
  }
  if ($fix.Count -gt 0) {
    if ($FixNet) {
      foreach ($c in $fix) { Write-Host "  apply: $c"; Invoke-Expression $c | Out-Null }
      Clear-DnsClientCache; $t = Test-Net
      Write-Host "  re-check: DNS=$([bool]$t.LabDns) Avi=$($t.Avi) Internet=$($t.Net)"
    } else {
      Warn 'Fix with these commands (elevated PowerShell), or set $env:HOLO_FIX_NET=''1'' and re-run:'
      $fix | ForEach-Object { Write-Host "      $_" -ForegroundColor Yellow }
    }
  }
}
if (-not $t.Net) { Warn 'Internet is required for installation. Fix connectivity and re-run.'; return }
if (-not ($t.LabDns -and $t.Avi)) { Warn 'Holodeck not reachable - continuing install (re-check later: python3 tools/holo.py discover).' }

# ------------------------------------------------------------------ 2. Korean font
Step '[2/8] Korean font (D2Coding) for console, Git Bash and Chrome'
$fontDir = Join-Path $env:windir 'Fonts'
$fontReg = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
$hasHangul = (Test-Path "$fontDir\malgun.ttf") -or (Test-Path "$fontDir\gulim.ttc")
$d2 = Join-Path $fontDir 'D2Coding-Ver1.3.2-20180524.ttf'
if (-not (Test-Path $d2)) {
  try {
    $zip = Join-Path $tmp 'd2coding.zip'; $ex = Join-Path $tmp 'd2coding'
    Invoke-WebRequest -Uri $FontUrl -OutFile $zip -UseBasicParsing -ErrorAction Stop
    Expand-Archive $zip $ex -Force -ErrorAction Stop
    foreach ($f in 'D2Coding-Ver1.3.2-20180524.ttf','D2CodingBold-Ver1.3.2-20180524.ttf') {
      Copy-Item (Join-Path (Join-Path $ex 'D2Coding') $f) $fontDir -Force -ErrorAction Stop
    }
    New-ItemProperty -Path $fontReg -Name 'D2Coding (TrueType)' -Value 'D2Coding-Ver1.3.2-20180524.ttf' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $fontReg -Name 'D2Coding Bold (TrueType)' -Value 'D2CodingBold-Ver1.3.2-20180524.ttf' -PropertyType String -Force | Out-Null
    if (Test-Path $d2) { Ok 'D2Coding installed' } else { Warn 'D2Coding copy did not complete' }
  } catch { Warn "Font install failed: $($_.Exception.Message)" }
} else { Ok 'D2Coding already installed' }
if (Test-Path $d2) {
  # make it selectable in classic console (conhost) and the default for new console windows
  $ttKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Console\TrueTypeFont'
  $names = @((Get-Item $ttKey).Property)
  if (-not ($names | Where-Object { (Get-ItemProperty $ttKey).$_ -eq 'D2Coding' })) {
    $k = '0'; while ($names -contains $k) { $k += '0' }
    New-ItemProperty -Path $ttKey -Name $k -Value 'D2Coding' -PropertyType String -Force | Out-Null
  }
  if (-not (Test-Path 'HKCU:\Console')) { New-Item 'HKCU:\Console' | Out-Null }
  Set-ItemProperty 'HKCU:\Console' -Name FaceName -Value 'D2Coding'
  Set-ItemProperty 'HKCU:\Console' -Name FontFamily -Value 0x36 -Type DWord
  Set-ItemProperty 'HKCU:\Console' -Name FontSize -Value 0x00120000 -Type DWord   # 18px
  # Git Bash (mintty)
  $mintty = Join-Path $env:USERPROFILE '.minttyrc'
  $lines = @(); if (Test-Path $mintty) { $lines = @(Get-Content $mintty | Where-Object { $_ -notmatch '^(Font|FontHeight|Charset|Locale)=' }) }
  $lines += @('Font=D2Coding','FontHeight=12','Locale=ko_KR','Charset=UTF-8')
  [IO.File]::WriteAllLines($mintty, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
  Ok 'Console + Git Bash font set to D2Coding (applies to NEW windows)'
}
if (-not $hasHangul -and -not (Test-Path $d2)) { Warn 'No Hangul font - Korean text will show as boxes.' }

# ------------------------------------------------------------------ 3. packages
Step '[3/8] Packages: Git, Python, Node.js, Chrome'
$winget = Have 'winget'
if (-not $winget) { Write-Host '  winget not available -> direct downloads' }
function Install-Pkg($name, $test, $wingetId, [scriptblock]$fallback) {
  Refresh-Path
  if (& $test) { Ok "$name (already installed)"; return }
  if ($winget) {
    winget install --id $wingetId -e --silent --accept-package-agreements --accept-source-agreements --scope machine 2>&1 | Out-Null
    Refresh-Path
  }
  if (-not (& $test)) {
    Write-Host "  $name : downloading installer..."
    try { & $fallback } catch { Warn "$name download/install error: $($_.Exception.Message)" }
    Refresh-Path
  }
  if (& $test) { Ok $name } else { Warn "$name install FAILED - install manually and re-run" }
}

Install-Pkg 'Git for Windows' { Test-Path 'C:\Program Files\Git\bin\bash.exe' } 'Git.Git' {
  $rel = Invoke-RestMethod https://api.github.com/repos/git-for-windows/git/releases/latest -UseBasicParsing
  $a = @($rel.assets) | Where-Object { $_.name -match '^Git-[\d.]+-64-bit\.exe$' } | Select-Object -First 1
  if (-not $a) { throw 'Git installer asset not found' }
  Download $a.browser_download_url "$tmp\git.exe"
  Start-Process "$tmp\git.exe" -ArgumentList '/VERYSILENT','/NORESTART','/SP-' -Wait
}
Install-Pkg 'Python 3' { (Have 'py') -or ((Have 'python') -and ((& python -V 2>&1) -match 'Python 3')) } 'Python.Python.3.12' {
  Download 'https://www.python.org/ftp/python/3.12.8/python-3.12.8-amd64.exe' "$tmp\python.exe"
  Start-Process "$tmp\python.exe" -ArgumentList '/quiet','InstallAllUsers=1','PrependPath=1','Include_launcher=1' -Wait
}
Install-Pkg 'Node.js LTS' { Have 'node' } 'OpenJS.NodeJS.LTS' {
  # PS 5.1 passes a JSON array down the pipeline as ONE object -> ForEach-Object unrolls it
  $idx = Invoke-RestMethod https://nodejs.org/dist/index.json -UseBasicParsing
  $lts = ($idx | ForEach-Object { $_ } | Where-Object { $_.lts -and ($_.files -contains 'win-x64-msi') } | Select-Object -First 1).version
  if (-not $lts -or $lts -notmatch '^v\d+\.\d+\.\d+$') { throw "could not determine Node LTS version ('$lts')" }
  Write-Host "  Node.js $lts"
  Download "https://nodejs.org/dist/$lts/node-$lts-x64.msi" "$tmp\node.msi"
  Start-Process msiexec.exe -ArgumentList '/i',"`"$tmp\node.msi`"",'/qn','/norestart' -Wait
}
$chromeExe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
Install-Pkg 'Google Chrome' { [bool]($chromeExe | Where-Object { Test-Path $_ }) } 'Google.Chrome' {
  Download 'https://dl.google.com/chrome/install/googlechromestandaloneenterprise64.msi' "$tmp\chrome.msi"
  Start-Process msiexec.exe -ArgumentList '/i',"`"$tmp\chrome.msi`"",'/qn','/norestart' -Wait
}
$Chrome = $chromeExe | Where-Object { Test-Path $_ } | Select-Object -First 1

# real python.exe (not the Microsoft Store alias)
$PyExe = $null
if (Have 'py') { $PyExe = (& py -3 -c "import sys;print(sys.executable)" 2>$null) }
if (-not $PyExe) { $PyExe = (Get-Command python -ErrorAction SilentlyContinue | Where-Object { $_.Source -notlike '*WindowsApps*' } | Select-Object -First 1).Source }
if ($PyExe) { Ok "python: $PyExe" } else { Warn 'python executable not found' }

# ------------------------------------------------------------------ 4. uv, Claude Code
Step '[4/8] uv, Claude Code'
# installers run in a child process so an 'exit' inside them cannot close this window
if (-not (Have 'uv')) { powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://astral.sh/uv/install.ps1 | iex"; Refresh-Path }
if (Have 'uv') { Ok "uv $((uv --version) -replace 'uv ','')" }
if (-not (Have 'claude')) { powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; irm https://claude.ai/install.ps1 | iex"; Refresh-Path }
$userPath = [Environment]::GetEnvironmentVariable('Path','User')
if ($userPath -notlike "*$env:USERPROFILE\.local\bin*") { [Environment]::SetEnvironmentVariable('Path', "$userPath;$env:USERPROFILE\.local\bin", 'User') }
Refresh-Path
if (Have 'claude') { Ok "claude $(claude --version)" } else { Warn 'Claude Code not found - open a new PowerShell and run: claude --version' }

# python3 command (repo scripts and CLAUDE.md use python3): copy python.exe -> python3.exe
$py3 = $null
if ($PyExe) {
  $py3 = Join-Path (Split-Path $PyExe) 'python3.exe'
  if (-not (Test-Path $py3)) { Copy-Item $PyExe $py3 }
  $env:Path = "$(Split-Path $PyExe);$env:Path"
}
[Environment]::SetEnvironmentVariable('PYTHONUTF8', '1', 'User'); $env:PYTHONUTF8 = '1'
if (Test-Path 'C:\Program Files\Git\bin\bash.exe') {
  [Environment]::SetEnvironmentVariable('CLAUDE_CODE_GIT_BASH_PATH', 'C:\Program Files\Git\bin\bash.exe', 'User')
}
if ($py3) { Ok "python3 -> $py3, PYTHONUTF8=1, CLAUDE_CODE_GIT_BASH_PATH" } else { Warn 'python3 alias skipped (no python)' }

# ------------------------------------------------------------------ 5. repo + credentials
Step "[5/8] Repository -> $Dest, credentials"
Refresh-Path
if (-not (Have 'git')) { Write-Host 'git not found - check Git for Windows install.' -ForegroundColor Red; return }
# --quiet + 2>$null : git writes progress to stderr, which PS 5.1 shows as red errors
if (Test-Path "$Dest\.git") { git -C $Dest pull --ff-only --quiet 2>$null } else { git clone --quiet $Repo $Dest 2>$null }
if (-not (Test-Path "$Dest\tools\holo.py")) { Write-Host "Repository download failed: $Dest" -ForegroundColor Red; return }
New-Item -ItemType Directory -Force "$Dest\state","$Dest\backup" | Out-Null
# folders created from an elevated window are owned by Administrators -> let non-elevated git use them
$safe = ($Dest -replace '\\','/')
if (-not ((git config --global --get-all safe.directory) -contains $safe)) { git config --global --add safe.directory $safe }
Ok "holoclaude ready ($(git -C $Dest log -1 --format=%h 2>$null))"

$credDir = Join-Path $env:USERPROFILE '.config\holoclaude'; $cred = Join-Path $credDir 'creds.env'
New-Item -ItemType Directory -Force $credDir | Out-Null
if (-not (Test-Path $cred) -or (Get-Item $cred).Length -eq 0) {
  $sec = Read-Host 'Holodeck common password (from the access-info page)' -AsSecureString
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
  $txt = "# holoclaude credentials - never commit`nHOLO_PASS=$plain`n# per-endpoint overrides: ALB_PASS=...  VC_WLD01_USER=administrator@wld.sso`n"
  [IO.File]::WriteAllText($cred, $txt, (New-Object Text.UTF8Encoding $false)); $plain = $null
  icacls $cred /inheritance:r /grant:r "$($env:USERDOMAIN)\$($env:USERNAME):(R,W)" | Out-Null
  Ok "saved (owner-only): $cred"
} else { Ok "using existing: $cred" }

# ------------------------------------------------------------------ 6. Playwright MCP
Step '[6/8] Claude Code -> Chrome control (Playwright MCP)'
$mcpProfile = Join-Path $env:LOCALAPPDATA 'holoclaude\mcp-browser'
Refresh-Path
if ((Have 'claude') -and (Have 'npx')) {
  & npx.cmd -y '@playwright/mcp@latest' --help *> $null   # pre-fetch the package (faster first start)
  claude mcp remove --scope user playwright *> $null
  # --% : pass the rest verbatim (PS 5.1 drops '--' otherwise). %LOCALAPPDATA% is expanded here.
  claude --% mcp add --scope user --transport stdio playwright -- cmd /c npx -y @playwright/mcp@latest --browser chrome --ignore-https-errors --user-data-dir "%LOCALAPPDATA%\holoclaude\mcp-browser"
  if ($LASTEXITCODE -eq 0) { Ok 'registered: playwright (check: claude mcp list)' } else { Warn 'MCP registration failed' }
} else { Warn 'claude or npx missing - MCP registration skipped (install Node.js and re-run)' }

# ------------------------------------------------------------------ 7. environment record
Step '[7/8] Environment record -> state\environment.md'
$mcpState = 'not registered'; if ((claude mcp list 2>$null) -match 'playwright') { $mcpState = 'registered' }
$fontState = 'missing'; if (Test-Path $d2) { $fontState = 'installed' }
$envmd = @(
  "# Install environment ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))",
  "- OS: Windows $([Environment]::OSVersion.Version) / host $env:COMPUTERNAME / user $env:USERDOMAIN\$env:USERNAME",
  "- Holodeck NIC: $($holo.InterfaceAlias) $($holo.IPAddress)/$($holo.PrefixLength) (setup.ps1 does not change network settings)",
  "- Mgmt NIC: $($mgmt.InterfaceAlias) $($mgmt.IPAddress)",
  "- admin: yes (installed from elevated PowerShell). Claude Code shell: Git Bash (else PowerShell). python3 -> $py3",
  "- font: D2Coding $fontState",
  "- browser: $Chrome",
  "- node: $(node -v 2>$null) / uv: $(uv --version 2>$null) / claude: $(claude --version 2>$null)",
  "- playwright MCP: $mcpState (Chrome profile $mcpProfile)"
)
[IO.File]::WriteAllLines("$Dest\state\environment.md", [string[]]$envmd, (New-Object Text.UTF8Encoding $false))
Ok 'environment.md'

# ------------------------------------------------------------------ 8. discovery + live view
Step '[8/8] Holodeck discovery + live view'
Push-Location $Dest
if ($PyExe) {
  & $PyExe tools/holo.py discover
  if (-not (Get-NetTCPConnection -LocalPort 8088 -State Listen -ErrorAction SilentlyContinue)) {
    $pyw = Join-Path (Split-Path $PyExe) 'pythonw.exe'; if (-not (Test-Path $pyw)) { $pyw = $PyExe }
    Start-Process -FilePath $pyw -ArgumentList 'tools/live.py' -WorkingDirectory $Dest `
      -RedirectStandardOutput "$Dest\state\live.log" -RedirectStandardError "$Dest\state\live.err"
    Start-Sleep 2
  }
  Start-Process explorer.exe 'http://127.0.0.1:8088'   # opens the default browser NON-elevated
}
Pop-Location

Write-Host ''
Write-Host '========================================================' -ForegroundColor Cyan
Write-Host ' Done. Open a NEW "Git Bash" window (Korean font applies to new windows):'
Write-Host '   cd ~/holoclaude'
Write-Host '   ./demo/run.sh list'
Write-Host '   ./demo/run.sh 06-chrome-alb      # Claude Code sets Avi DNS/NTP through Chrome'
Write-Host ' First "claude" run asks you to log in to Claude once (browser).'
Write-Host '========================================================' -ForegroundColor Cyan
