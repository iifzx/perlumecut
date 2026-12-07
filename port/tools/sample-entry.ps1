# 任意基准入口的采样：跑到指定按钮，拉 diag/mp4/结果文本，算哈希与 framemd5
# 用法：
#   .\sample-entry.ps1 -Entry '74 · 4K自动·解码预取（线程并行）' -Name 'rate-4k-auto-ahead' -Label v43-74 -OutDir ...\r36
param(
  [Parameter(Mandatory = $true)][string]$Entry,
  [Parameter(Mandatory = $true)][string]$Name,
  [Parameter(Mandatory = $true)][string]$Label,
  [Parameter(Mandatory = $true)][string]$OutDir
)

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Base = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$Ffmpeg = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\ffmpeg\ffmpeg-9.1-essentials_build\bin\ffmpeg.exe'
$Drive = Join-Path $PSScriptRoot 'drive.ps1'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Get-Texts { & $Drive texts 2>$null }

function Click-BenchPage {
  # 预览页可能已经向下滚过，标题栏（含“基准页”）在上方视口外：先回顶。
  for ($i = 0; $i -lt 4; $i++) {
    & $Hdc shell 'uitest uiInput swipe 1440 400 1440 1600 400 2>&1' | Out-Null
    Start-Sleep -Milliseconds 700
  }
  $texts = Get-Texts
  $bench = $texts | Where-Object { $_ -match '\]\s*基准页' } | Select-Object -First 1
  if ($bench) {
    $m = [regex]::Match($bench, '\[\[(\d+),(\d+)\]\[(\d+),(\d+)\]\]')
    if ($m.Success) {
      $x = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
      $y = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
      & $Hdc shell uitest uiInput click $x $y | Out-Null
      Start-Sleep -Seconds 2
      return $true
    }
  }
  return $false
}

function Ensure-BenchPage {
  $texts = Get-Texts
  if ($texts | Where-Object { $_ -match 'Phase 3 基准|渲染基准' }) { return }
  if (Click-BenchPage) { return }
  & $Hdc shell 'power-shell wakeup 2>&1' | Out-Null
  Start-Sleep -Seconds 2
  & $Hdc shell 'aa start -a EntryAbility -b com.concutharmony.editor 2>&1' | Out-Null
  Start-Sleep -Seconds 6
  $texts = Get-Texts
  if ($texts | Where-Object { $_ -match 'Phase 3 基准|渲染基准' }) { return }
  if (-not (Click-BenchPage)) {
    throw 'bench page button not found'
  }
}

function Ensure-Visible([string]$Prefix) {
  for ($i = 0; $i -lt 14; $i++) {
    & $Hdc shell 'uitest uiInput swipe 1440 500 1440 1500 500 2>&1' | Out-Null
    Start-Sleep -Milliseconds 700
  }
  for ($i = 0; $i -lt 20; $i++) {
    $texts = Get-Texts
    $hit = ($texts | Where-Object { $_ -match "\]\s*$([regex]::Escape($Prefix))" } | Select-Object -First 1)
    if ($hit) { return $hit }
    & $Hdc shell 'uitest uiInput swipe 1440 1400 1440 850 400 2>&1' | Out-Null
    Start-Sleep -Milliseconds 700
  }
  throw "entry not visible: $Prefix"
}

$upSec = ((Get-Date) - [datetime]::ParseExact((& $Hdc shell 'uptime -s').Trim(), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)).TotalSeconds
Write-Output "[$(Get-Date -Format 'HH:mm:ss')] $Label at uptime $([int]$upSec)s"
Ensure-BenchPage
Ensure-Visible $Entry | Out-Null

$result = & $Drive click $Entry 20
$result | Out-File (Join-Path $OutDir "$Label-summary.txt") -Encoding utf8

& $Hdc file recv "$Base/$Name.diag.txt" (Join-Path $OutDir "$Label.diag.txt") 2>&1 | Out-Null
& $Hdc file recv "$Base/$Name.mp4" (Join-Path $OutDir "$Label.mp4") 2>&1 | Out-Null
& $Hdc file recv "$Base/rate-$Name.txt" (Join-Path $OutDir "$Label.txt") 2>&1 | Out-Null

$mp4 = Join-Path $OutDir "$Label.mp4"
$diag = Join-Path $OutDir "$Label.diag.txt"
$frame = Join-Path $OutDir "$Label.framemd5"
$mp4Hash = (Get-FileHash -LiteralPath $mp4 -Algorithm SHA256).Hash.ToLowerInvariant()
$lines = & $Ffmpeg -hide_banner -loglevel error -i $mp4 -f framemd5 - 2>$null
[IO.File]::WriteAllText($frame, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
$frameHash = (Get-FileHash -LiteralPath $frame -Algorithm SHA256).Hash.ToLowerInvariant()
$state = (Get-Content -LiteralPath $diag | Select-String -Pattern 'decode state:' | Select-Object -Last 1).Line
$state = $state -replace '^\[[^\]]+\]\s*', ''
$sum = Get-Content -LiteralPath (Join-Path $OutDir "$Label.txt") -Raw
$total = (($sum -split "`n") | Where-Object { $_ -match '总 ' } | Select-Object -First 1).Trim()
$line = "$Label | up=$([int]$upSec)s | $total | $state | mp4=$($mp4Hash.Substring(0,8))… | framemd5=$($frameHash.Substring(0,8))…"
Add-Content -LiteralPath (Join-Path $OutDir 'results.txt') -Value $line -Encoding utf8
Write-Output $line
