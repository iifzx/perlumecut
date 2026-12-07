# 运行时长采样：等到指定开机时长，自动跑入口 52 并落证据
# 用法：
#   .\sample-runtime.ps1 -Label up120 -TargetMinutes 120
#   .\sample-runtime.ps1 -Label up85                 # 立即跑一趟
# 说明：脚本会唤醒/解锁、拉起应用、滚动到入口 52；每次采样写 4 个文件并追加 runtime-log.txt
param(
  [Parameter(Mandatory = $true)][string]$Label,
  [int]$TargetMinutes = 0,
  [string]$Entry = '52 · 自动出口：4K（应选直出）',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r33',
  [int]$PollSeconds = 60
)

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Base = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$Ffmpeg = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\ffmpeg\ffmpeg-9.1-essentials_build\bin\ffmpeg.exe'
$Drive = Join-Path $PSScriptRoot 'drive.ps1'
$Log = Join-Path $OutDir 'runtime-log.txt'

function Get-UptimeSeconds {
  $bootText = (& $Hdc shell 'uptime -s 2>/dev/null').Trim()
  if (-not $bootText) { throw 'cannot read boot time' }
  $boot = [datetime]::ParseExact($bootText, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
  return ((Get-Date) - $boot).TotalSeconds
}

function Get-Texts {
  & $Drive texts 2>$null
}

function Test-AppVisible {
  $texts = Get-Texts
  return [bool]($texts | Where-Object { $_ -match '\d+\s*·\s' } | Select-Object -First 1)
}

function Ensure-AwakeAndApp {
  if (Test-AppVisible) { return $true }
  & $Hdc shell 'power-shell wakeup 2>&1' | Out-Null
  Start-Sleep -Seconds 2
  & $Hdc shell 'uitest uiInput swipe 1440 1700 1440 600 300 2>&1' | Out-Null
  Start-Sleep -Seconds 2
  if (-not (Test-AppVisible)) {
    & $Hdc shell 'aa start -a EntryAbility -b com.concutharmony.editor 2>&1' | Out-Null
    Start-Sleep -Seconds 5
  }
  return [bool](Test-AppVisible)
}

function Ensure-Visible([string]$Prefix) {
  # 先回到列表顶部，再小步向下找；入口列表在 71 之后会绕回 32，按编号比较方向不可靠
  for ($i = 0; $i -lt 14; $i++) {
    & $Hdc shell 'uitest uiInput swipe 1440 500 1440 1500 500 2>&1' | Out-Null
    Start-Sleep -Milliseconds 800
  }
  for ($i = 0; $i -lt 16; $i++) {
    $texts = Get-Texts
    $hit = ($texts | Where-Object { $_ -match "^\[\[.+\]\]\s*$([regex]::Escape($Prefix))" } | Select-Object -First 1)
    if (-not $hit) { $hit = ($texts | Where-Object { $_ -match "\]\s*$([regex]::Escape($Prefix))" } | Select-Object -First 1) }
    if ($hit) { return $hit }
    & $Hdc shell 'uitest uiInput swipe 1440 1400 1440 900 400 2>&1' | Out-Null
    Start-Sleep -Milliseconds 800
  }
  throw "entry not visible: $Prefix"
}

# ---- 等到目标开机时长 ----
if ($TargetMinutes -gt 0) {
  $target = $TargetMinutes * 60
  while ($true) {
    $up = Get-UptimeSeconds
    if ($up -ge $target) { break }
    $remain = [int]($target - $up)
    Write-Output "[$(Get-Date -Format 'HH:mm:ss')] uptime $([int]$up)s, waiting ${remain}s for $TargetMinutes min"
    Start-Sleep -Seconds ([Math]::Min($PollSeconds, $remain + 5))
  }
}

$upSec = Get-UptimeSeconds
Write-Output "[$(Get-Date -Format 'HH:mm:ss')] sampling $Label at uptime $([int]$upSec)s"
Ensure-AwakeAndApp | Out-Null
Ensure-Visible $Entry | Out-Null

# ---- 跑入口 ----
$result = & $Drive click $Entry 18
$result | Out-File (Join-Path $OutDir "$Label-summary.txt") -Encoding utf8

# ---- 拉证据 ----
& $Hdc file recv "$Base/rate-4k-auto.diag.txt" (Join-Path $OutDir "$Label-4k.diag.txt") 2>&1 | Out-Null
& $Hdc file recv "$Base/rate-4k-auto.mp4" (Join-Path $OutDir "$Label-4k.mp4") 2>&1 | Out-Null
& $Hdc file recv "$Base/rate-rate-4k-auto.txt" (Join-Path $OutDir "$Label-4k.txt") 2>&1 | Out-Null

$mp4 = Join-Path $OutDir "$Label-4k.mp4"
$diag = Join-Path $OutDir "$Label-4k.diag.txt"
$frame = Join-Path $OutDir "$Label-4k.framemd5"

$mp4Hash = (Get-FileHash -LiteralPath $mp4 -Algorithm SHA256).Hash.ToLowerInvariant()
$lines = & $Ffmpeg -hide_banner -loglevel error -i $mp4 -f framemd5 - 2>$null
[IO.File]::WriteAllText($frame, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
$frameHash = (Get-FileHash -LiteralPath $frame -Algorithm SHA256).Hash.ToLowerInvariant()
$state = (Get-Content -LiteralPath $diag | Select-String -Pattern 'decode state:' | Select-Object -Last 1).Line
$state = $state -replace '^\[[^\]]+\]\s*', ''
$state = $state -replace '\s*·\s*', ' · '
$summary = Get-Content -LiteralPath (Join-Path $OutDir "$Label-4k.txt") -Raw
$total = (($summary -split "`n") | Where-Object { $_ -match '总 ' } | Select-Object -First 1).Trim()

# ---- 系统面 ----
$sys = @()
$sys += & $Hdc shell 'uptime'
$sys += & $Hdc shell 'hidumper --cpuusage 2>&1 | grep -E "Load average|Total:"'
$sys += & $Hdc shell 'hidumper -s ThermalService -a -t 2>&1'
$sys | Out-File (Join-Path $OutDir "$Label-system.txt") -Encoding utf8

# ---- 记账 ----
$line = "$Label | up=$([int]$upSec)s | $total | $state | mp4=$($mp4Hash.Substring(0,8))… | framemd5=$($frameHash.Substring(0,8))…"
Add-Content -LiteralPath $Log -Value $line -Encoding utf8
Write-Output $line
