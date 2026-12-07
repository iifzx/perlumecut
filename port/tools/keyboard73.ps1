param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r73'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r73-layout.json'
$LocalLayout = Join-Path $OutDir 'r73-layout.json'
$LogFile = Join-Path $OutDir 'r73-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r73-keyboard-summary.txt'
Start-Transcript -Path $LogFile -Force | Out-Null

function Click([int]$x, [int]$y, [int]$wait = 350) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}

function Key([int[]]$downs, [int[]]$ups) {
  $args = @('-K')
  foreach ($code in $downs) { $args += @('-d', [string]$code, '-i', '60') }
  foreach ($code in $ups) { $args += @('-u', [string]$code, '-i', '60') }
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds 250
}

function Chord([int]$modifier, [int]$code) {
  Key @($modifier, $code) @($code, $modifier)
}

function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}

function DumpLayout {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    if (Test-Path -LiteralPath $LocalLayout) { Remove-Item -LiteralPath $LocalLayout -Force }
    & $Hdc shell uitest dumpLayout -p $RemoteLayout | Out-Null
    & $Hdc file recv $RemoteLayout $LocalLayout | Out-Null
    if (Test-Path -LiteralPath $LocalLayout) { return }
    Start-Sleep -Milliseconds 300
  }
  throw "dumpLayout failed: $RemoteLayout"
}

function EnsureHud {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    DumpLayout
    $text = Get-Content -LiteralPath $LocalLayout -Raw -Encoding UTF8
    if ($text.Contains('running=')) { return }
    Click 20 1850 500
  }
  throw 'HUD unavailable'
}

function Stats {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    EnsureHud
    $line = (& $StatsTool -Keys | Out-String).Trim()
    if ($line -and -not $line.StartsWith('NO_STATS')) { return $line }
    Click 20 1850 500
  }
  throw "stats unavailable: $line"
}

function StatText([string]$line, [string]$name) {
  $match = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $match.Success) { throw "missing stat $name in: $line" }
  return $match.Groups[1].Value
}

function Stat([string]$line, [string]$name) { return [int64](StatText $line $name) }

function AssertEqual($actual, $expected, [string]$message) {
  if ($actual -ne $expected) { throw "$message (actual=$actual expected=$expected)" }
}

function AssertNoRuntimeErrors([string]$line) {
  AssertEqual (Stat $line 'input_errors') 0 'input_errors must remain zero'
  AssertEqual (Stat $line 'present_fails') 0 'present_fails must remain zero'
  AssertEqual (StatText $line 'gl_surface_error') 'none' 'gl_surface_error must remain none'
}

function KeyDelta([string]$before, [string]$after, [string]$label) {
  $received = (Stat $after 'key_received') - (Stat $before 'key_received')
  $down = (Stat $after 'key_down') - (Stat $before 'key_down')
  $up = (Stat $after 'key_up') - (Stat $before 'key_up')
  Write-Output "delta $label received=$received down=$down up=$up"
  return $received
}

try {
  & $Hdc shell power-shell wakeup | Out-Null
  & $Hdc shell uitest uiInput swipe 1440 1860 1440 300 120 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 8

  # 打开最近工程（启动页第一张工程卡片缩略图）。
  Click 759 440 3000
  Shot 'r73-00-base'

  # 选中第 1 条标题片段（单一片段选择）。
  Click 400 1402 700
  Shot 'r73-01-one-selected'

  # ── Ctrl+D 复制：官方只在“唯一选中”时复制 ──
  $s0 = Stats
  Chord 29 32
  Start-Sleep -Milliseconds 500
  Shot 'r73-02-ctrl-d-duplicate'
  $s1 = Stats
  $dCtrlD = KeyDelta $s0 $s1 'ctrl-d'

  # 撤销复制。
  Chord 29 44
  Start-Sleep -Milliseconds 500
  Shot 'r73-03-ctrl-z-after-dup'

  # ── Ctrl+C / Ctrl+V：复制选中片段并在播放头粘贴 ──
  Chord 29 46
  Start-Sleep -Milliseconds 300
  Click 423 1302 500   # 时间线标尺 1s 处 -> 播放头进入片段内部
  Chord 29 47
  Start-Sleep -Milliseconds 500
  Shot 'r73-04-ctrl-c-v-paste'

  # ── Ctrl+B 分割：播放头在片段内，选中片段 ──
  Click 400 1402 500
  Click 423 1302 500
  Chord 29 48
  Start-Sleep -Milliseconds 500
  Shot 'r73-05-ctrl-b-split'

  # ── Shift+Del 波纹删除：选中分割后的左半段 ──
  Click 380 1402 500
  Key @(42, 111) @(111, 42)
  Start-Sleep -Milliseconds 500
  Shot 'r73-06-shift-del-ripple'

  # ── Ctrl+Shift+Z 重做；先撤销一次 ──
  Chord 29 44
  Start-Sleep -Milliseconds 500
  Shot 'r73-07-undo-before-redo'
  Key @(29, 42, 44) @(44, 42, 29)
  Start-Sleep -Milliseconds 500
  Shot 'r73-08-ctrl-shift-z-redo'

  # ── Ctrl+= / Ctrl+- 时间线缩放 ──
  Shot 'r73-09-zoom-before'
  Chord 29 13
  Start-Sleep -Milliseconds 400
  Chord 29 13
  Start-Sleep -Milliseconds 500
  Shot 'r73-10-ctrl-equal-zoom-in'
  Chord 29 12
  Start-Sleep -Milliseconds 400
  Chord 29 12
  Start-Sleep -Milliseconds 500
  Shot 'r73-11-ctrl-minus-zoom-out'

  # ── 字母工具键：B / H / N / S / M ──
  Key @(48) @(48); Start-Sleep -Milliseconds 400; Shot 'r73-12-key-b-split-tool'
  Key @(35) @(35); Start-Sleep -Milliseconds 400; Shot 'r73-13-key-h-pan'
  Key @(49) @(49); Start-Sleep -Milliseconds 400; Shot 'r73-14-key-n-snap'
  Key @(31) @(31); Start-Sleep -Milliseconds 400; Shot 'r73-15-key-s-preview-axis'
  Click 400 1402 500
  Key @(50) @(50); Start-Sleep -Milliseconds 400; Shot 'r73-16-key-m-mute'
  Chord 29 44
  Start-Sleep -Milliseconds 400

  # ── Ctrl+E 导出：平台是否吞按下 ──
  Click 900 1500 400
  $e0 = Stats
  Chord 29 18
  Start-Sleep -Milliseconds 800
  Shot 'r73-17-ctrl-e-export'
  $e1 = Stats
  $dCtrlE = KeyDelta $e0 $e1 'ctrl-e'

  # ── Ctrl+W：窗口保留键，最后测，可能关闭工程 ──
  $w0 = Stats
  Chord 29 17
  Start-Sleep -Milliseconds 800
  Shot 'r73-18-ctrl-w'
  $w1 = Stats
  $dCtrlW = KeyDelta $w0 $w1 'ctrl-w'

  $final = Stats
  AssertNoRuntimeErrors $final
  $summary = @(
    "KEYBOARD73_DONE ctrl_d_received=$dCtrlD ctrl_e_received=$dCtrlE ctrl_w_received=$dCtrlW runtime_errors=pass"
    "STATS_BASE $s0"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD73_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
