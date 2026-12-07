# 同一入口连跑多趟：只滚一次列表，之后每趟 dumpLayout 找按钮、点、等结果、拉三件套。
# 用法：
#   .\sample-runs.ps1 -Entry '53 · 1080p自动·预取（线程并行）' -Name 'rate-1080-auto' `
#       -LabelPrefix v52-53 -Runs 5 -OutDir ..\testdata\r42
param(
  [Parameter(Mandatory = $true)][string]$Entry,
  [Parameter(Mandatory = $true)][string]$Name,
  [Parameter(Mandatory = $true)][string]$LabelPrefix,
  [Parameter(Mandatory = $true)][int]$Runs,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [int]$StartIndex = 1
)

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Base = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$Ffmpeg = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\ffmpeg\ffmpeg-9.1-essentials_build\bin\ffmpeg.exe'
$Remote = '/data/local/tmp/concutharmony/live.json'
$Local = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\live.json'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Get-Texts {
  & $Hdc shell uitest dumpLayout -p $Remote | Out-Null
  & $Hdc file recv $Remote $Local 2>&1 | Out-Null
  $root = Get-Content -LiteralPath $Local -Raw -Encoding UTF8 | ConvertFrom-Json
  $items = [System.Collections.ArrayList]::new()
  $stack = [System.Collections.Stack]::new()
  $stack.Push($root)
  while ($stack.Count -gt 0) {
    $node = $stack.Pop()
    if ($null -ne $node.attributes -and $node.attributes.text) {
      [void]$items.Add([pscustomobject]@{ Text = [string]$node.attributes.text; Bounds = [string]$node.attributes.bounds })
    }
    if ($null -ne $node.children) {
      foreach ($child in $node.children) { $stack.Push($child) }
    }
  }
  return $items
}

function Click-BenchPage {
  for ($i = 0; $i -lt 4; $i++) {
    & $Hdc shell 'uitest uiInput swipe 1440 400 1440 1600 400 2>&1' | Out-Null
    Start-Sleep -Milliseconds 700
  }
  $bench = (Get-Texts) | Where-Object { $_.Text -eq '基准页' } | Select-Object -First 1
  if ($bench) {
    $m = [regex]::Match($bench.Bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $x = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $y = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    & $Hdc shell uitest uiInput click $x $y | Out-Null
    Start-Sleep -Seconds 2
  }
}

function Test-BenchPage {
  (Get-Texts) | Where-Object { $_.Text -match '^\d+ ·' } | Select-Object -First 1
}

function Ensure-BenchPage {
  if (Test-BenchPage) { return }
  Click-BenchPage
  if (Test-BenchPage) { return }
  & $Hdc shell 'power-shell wakeup 2>&1' | Out-Null
  Start-Sleep -Seconds 2
  & $Hdc shell 'aa start -a EntryAbility -b com.concutharmony.editor 2>&1' | Out-Null
  Start-Sleep -Seconds 6
  Click-BenchPage
  if (-not (Test-BenchPage)) { throw 'bench page not found' }
}

function Find-Entry {
  (Get-Texts) | Where-Object { $_.Text.StartsWith($Entry) } | Select-Object -First 1
}

function Ensure-Visible {
  $hit = Find-Entry
  if ($hit) { return $hit }
  for ($i = 0; $i -lt 20; $i++) {
    & $Hdc shell 'uitest uiInput swipe 1440 1400 1440 850 400 2>&1' | Out-Null
    Start-Sleep -Milliseconds 700
    $hit = Find-Entry
    if ($hit) { return $hit }
  }
  throw "entry not visible: $Entry"
}

$upText = (& $Hdc shell uptime -s | Select-Object -First 1)
$upSec = ((Get-Date) - [datetime]::ParseExact($upText.Trim(), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)).TotalSeconds
Ensure-BenchPage
Ensure-Visible | Out-Null

for ($run = $StartIndex; $run -lt ($StartIndex + $Runs); $run++) {
  $label = "$LabelPrefix$([char](96 + $run))"
  $hit = Ensure-Visible
  $m = [regex]::Match($hit.Bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  $x = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
  $y = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
  $began = Get-Date
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  # 按钮点击后 message 以 … 结尾；等它消失即这一趟结束。
  $deadline = (Get-Date).AddSeconds(180)
  Start-Sleep -Seconds 3
  while ((Get-Date) -lt $deadline) {
    $busy = (Get-Texts) | Where-Object { $_.Text.EndsWith('…') } | Select-Object -First 1
    if ($null -eq $busy) { break }
    Start-Sleep -Seconds 2
  }
  $elapsed = ((Get-Date) - $began).TotalSeconds
  & $Hdc file recv "$Base/$Name.diag.txt" (Join-Path $OutDir "$label.diag.txt") 2>&1 | Out-Null
  & $Hdc file recv "$Base/$Name.mp4" (Join-Path $OutDir "$label.mp4") 2>&1 | Out-Null
  & $Hdc file recv "$Base/rate-$Name.txt" (Join-Path $OutDir "$label.txt") 2>&1 | Out-Null

  $mp4 = Join-Path $OutDir "$label.mp4"
  $frame = Join-Path $OutDir "$label.framemd5"
  $mp4Hash = (Get-FileHash -LiteralPath $mp4 -Algorithm SHA256).Hash.ToLowerInvariant()
  $lines = & $Ffmpeg -hide_banner -loglevel error -i $mp4 -f framemd5 - 2>$null
  [IO.File]::WriteAllText($frame, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
  $frameHash = (Get-FileHash -LiteralPath $frame -Algorithm SHA256).Hash.ToLowerInvariant()
  $sum = Get-Content -LiteralPath (Join-Path $OutDir "$label.txt") -Raw -Encoding UTF8
  $total = (($sum -split "`n") | Where-Object { $_ -match '总 ' } | Select-Object -First 1).Trim()
  $eos = (Get-Content -LiteralPath (Join-Path $OutDir "$label.diag.txt") | Select-String -Pattern 'eos drain:' | Select-Object -Last 1).Line
  $eos = $eos -replace '^\[[^\]]+\]\s*', ''
  $line = "$label | up=$([int]$upSec)s | wall=$([int]$elapsed)s | $total | $eos | mp4=$($mp4Hash.Substring(0,8))… | framemd5=$($frameHash.Substring(0,8))…"
  Add-Content -LiteralPath (Join-Path $OutDir 'results.txt') -Value $line -Encoding utf8
  Write-Output $line
}
