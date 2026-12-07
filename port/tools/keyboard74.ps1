param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r74'
)

# r74: Ctrl+C/V under a keyboard selection, Ctrl+=/- with the seconds-per-pixel
# probe, Ctrl+Y, Shift+Backspace, Up/Down and Shift+Left/Right.
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r74-layout.json'
$LocalLayout = Join-Path $OutDir 'r74-layout.json'
$LogFile = Join-Path $OutDir 'r74-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r74-keyboard-summary.txt'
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
  AssertEqual (StatText $line 'gl_surface_error') 'none' 'gl_surface_error must be none'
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

  # 打开最近工程。
  Click 759 440 3000
  Shot 'r74-00-base'

  # ── 1. 键盘选中一个片段后 Ctrl+C，读 clipboard_len ──
  Click 400 1402 700
  Shot 'r74-01-one-selected'
  $a0 = Stats
  Chord 29 46
  Start-Sleep -Milliseconds 400
  $a1 = Stats
  $dCopyOne = KeyDelta $a0 $a1 'ctrl-c-one'
  $clipOne = Stat $a1 'clipboard_len'
  Write-Output "ctrl-c-one clipboard_len=$clipOne copy_calls=$(Stat $a1 'copy_calls')"
  Shot 'r74-02-ctrl-c-one'

  # ── 2. 点标尺把播放头放到 1s（同时清空选择），Ctrl+V ──
  Click 423 1302 500
  $b0 = Stats
  Chord 29 47
  Start-Sleep -Milliseconds 500
  $b1 = Stats
  $dPasteOne = KeyDelta $b0 $b1 'ctrl-v-one'
  $pastedOne = Stat $b1 'pasted_clips'
  Write-Output "ctrl-v-one pasted=$pastedOne paste_calls=$(Stat $b1 'paste_calls')"
  Shot 'r74-03-ctrl-v-one'

  # ── 3. 撤销、Ctrl+Y 重做 ──
  Chord 29 44
  Start-Sleep -Milliseconds 500
  Shot 'r74-04-undo-paste'
  $c0 = Stats
  Chord 29 21
  Start-Sleep -Milliseconds 500
  $c1 = Stats
  $dRedoY = KeyDelta $c0 $c1 'ctrl-y'
  Shot 'r74-05-ctrl-y-redo'

  # ── 4. 全选 5 条后复制，标尺定位再粘贴 5 条 ──
  Chord 29 30
  Start-Sleep -Milliseconds 400
  Chord 29 46
  Start-Sleep -Milliseconds 400
  $d0 = Stats
  $clipAll = Stat $d0 'clipboard_len'
  Write-Output "ctrl-a-c clipboard_len=$clipAll copy_calls=$(Stat $d0 'copy_calls')"
  Shot 'r74-06-ctrl-a-c-five'
  Click 423 1302 500
  Chord 29 47
  Start-Sleep -Milliseconds 500
  $d1 = Stats
  $pastedAll = Stat $d1 'pasted_clips'
  Write-Output "ctrl-v-five pasted=$pastedAll paste_calls=$(Stat $d1 'paste_calls')"
  Shot 'r74-07-ctrl-v-five'

  # ── 5. Ctrl+= / Ctrl+- 缩放，读 timeline_spp ──
  Click 423 1302 400
  $z0 = Stats
  $spp0 = StatText $z0 'timeline_spp'
  $zoom0 = Stat $z0 'zoom_calls'
  Chord 29 13
  Start-Sleep -Milliseconds 400
  Chord 29 13
  Start-Sleep -Milliseconds 500
  $z1 = Stats
  $spp1 = StatText $z1 'timeline_spp'
  $zoom1 = Stat $z1 'zoom_calls'
  Write-Output "zoom-in spp $spp0 -> $spp1 calls $zoom0 -> $zoom1"
  Shot 'r74-08-ctrl-equal-zoom-in'
  Chord 29 12
  Start-Sleep -Milliseconds 400
  Chord 29 12
  Start-Sleep -Milliseconds 400
  Chord 29 12
  Start-Sleep -Milliseconds 400
  Chord 29 12
  Start-Sleep -Milliseconds 500
  $z2 = Stats
  $spp2 = StatText $z2 'timeline_spp'
  $zoom2 = Stat $z2 'zoom_calls'
  Write-Output "zoom-out spp $spp1 -> $spp2 calls $zoom1 -> $zoom2"
  Shot 'r74-09-ctrl-minus-zoom-out'

  # ── 6. Shift+Backspace 波纹删除（单击未选中片段，只选中一个） ──
  Click 400 1402 600
  $r0 = Stats
  Key @(42, 14) @(14, 42)
  Start-Sleep -Milliseconds 500
  $r1 = Stats
  $dRipple = KeyDelta $r0 $r1 'shift-backspace'
  Shot 'r74-10-shift-backspace-ripple'

  # ── 7. Up / Down 跳剪辑点（播放头 1s） ──
  Click 423 1302 400
  Shot 'r74-11-playhead-1s'
  Key @(103) @(103); Start-Sleep -Milliseconds 500; Shot 'r74-12-up-prev-edit'
  Key @(108) @(108); Start-Sleep -Milliseconds 500; Shot 'r74-13-down-next-edit'

  # ── 8. Shift+Left / Shift+Right 十帧步进 ──
  Key @(42, 105) @(105, 42); Start-Sleep -Milliseconds 500; Shot 'r74-14-shift-left-10'
  Key @(42, 106) @(106, 42); Start-Sleep -Milliseconds 500; Shot 'r74-15-shift-right-10'

  $final = Stats
  AssertNoRuntimeErrors $final
  $summary = @(
    "KEYBOARD74_DONE copy_one=$clipOne pasted_one=$pastedOne pasted_all=$pastedAll spp=$spp0->$spp1->$spp2 ctrl_y_received=$dRedoY ripple_received=$dRipple runtime_errors=pass"
    "STATS_A0 $a0"
    "STATS_B1 $b1"
    "STATS_D0 $d0"
    "STATS_Z0 $z0"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD74_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
