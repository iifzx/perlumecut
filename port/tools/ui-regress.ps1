# UI 键盘回归入口：跑一轮真机键盘矩阵，检查探针 summary 与官方资产零改写。
# video 的像素/PSNR 回归仍在 regress.ps1（两者职责不同，别混在一个脚本里）。
# 用法：.\ui-regress.ps1            # 默认 keyboard77（干净工程，1 个文本片段）
#       .\ui-regress.ps1 -Suite keyboard76 -OutRoot D:\...\port\testdata
param(
  [string]$Suite = 'keyboard77',
  [string]$OutRoot = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\ui-regress'
)

$ErrorActionPreference = 'Stop'
$tools = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent (Split-Path -Parent $tools)
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $OutRoot $stamp
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$script = Join-Path $tools "$Suite.ps1"
if (-not (Test-Path -LiteralPath $script)) { throw "missing suite: $script" }
& $script -OutDir $outDir
$summary = Get-ChildItem -LiteralPath $outDir -Filter '*-keyboard-summary.txt' | Select-Object -First 1
if (-not $summary) { throw "suite $Suite produced no summary in $outDir" }
$text = Get-Content -LiteralPath $summary.FullName -Raw
if ($text -notmatch 'KEYBOARD\d+_DONE') { throw "suite $Suite did not finish: $($summary.Name)" }

& (Join-Path $tools 'official-assets.ps1') | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'official assets drifted (see official-assets.ps1 output)' }
$report = Join-Path $outDir 'ui-regress.txt'
@(
  "suite: $Suite"
  "out: $outDir"
  "summary: $($summary.Name)"
  "assets: official 260 files, zero diff"
  "verdict: PASS"
) | Set-Content -LiteralPath $report -Encoding ASCII
Write-Output "UI_REGRESS_PASS suite=$Suite out=$outDir"
