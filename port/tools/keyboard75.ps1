param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r75'
)

# r75: locate the Ctrl+=/- gate with chord/action/gate probes, retest
# Shift+Backspace with a single selection and clip counts, Up/Down from the
# middle of the cut, Q/W destructive pair with undo, Ctrl+O/Q platform notes.
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r75-layout.json'
$LocalLayout = Join-Path $OutDir 'r75-layout.json'
$LogFile = Join-Path $OutDir 'r75-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r75-keyboard-summary.txt'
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

function ProbeLine([string]$line, [string]$label) {
  $chord = StatText $line 'last_chord'
  $action = StatText $line 'last_action'
  $gate = StatText $line 'chord_gate'
  $calls = Stat $line 'chord_calls'
  $dispatch = Stat $line 'dispatch_calls'
  $clips = Stat $line 'clip_count'
  $selected = Stat $line 'selection_count'
  Write-Output "$label chord=$chord action=$action gate=$gate chord_calls=$calls dispatch=$dispatch clips=$clips selected=$selected"
}

try {
  & $Hdc shell power-shell wakeup | Out-Null
  & $Hdc shell uitest uiInput swipe 1440 1860 1440 300 120 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 8

  # 打开最近工程。
  Click 759 440 3000
  Shot 'r75-00-base'
  $base = Stats
  ProbeLine $base 'base'

  # ── 1. Ctrl+= / Ctrl+-：chord → action → gate 三段定位 ──
  Click 423 1302 600
  $z0 = Stats
  $calls0 = Stat $z0 'chord_calls'
  $spp0 = StatText $z0 'timeline_spp'
  $zoom0 = Stat $z0 'zoom_calls'
  Chord 29 13
  Start-Sleep -Milliseconds 400
  Chord 29 13
  Start-Sleep -Milliseconds 500
  $z1 = Stats
  $calls1 = Stat $z1 'chord_calls'
  $spp1 = StatText $z1 'timeline_spp'
  $zoom1 = Stat $z1 'zoom_calls'
  ProbeLine $z1 'ctrl-equal'
  Write-Output "zoom-in spp $spp0 -> $spp1 calls $zoom0 -> $zoom1 chord_calls $calls0 -> $calls1"
  Shot 'r75-01-ctrl-equal-zoom-in'

  Chord 29 12
  Start-Sleep -Milliseconds 400
  Chord 29 12
  Start-Sleep -Milliseconds 500
  $z2 = Stats
  $spp2 = StatText $z2 'timeline_spp'
  $zoom2 = Stat $z2 'zoom_calls'
  ProbeLine $z2 'ctrl-minus'
  Write-Output "zoom-out spp $spp1 -> $spp2 calls $zoom1 -> $zoom2"
  Shot 'r75-02-ctrl-minus-zoom-out'

  # ── 2. 单选一个片段后 Shift+Backspace，clip_count 前后对照 ──
  Click 400 1402 700
  $r0 = Stats
  ProbeLine $r0 'before-ripple'
  Key @(42, 14) @(14, 42)
  Start-Sleep -Milliseconds 600
  $r1 = Stats
  ProbeLine $r1 'after-ripple'
  Write-Output "ripple clips $(Stat $r0 'clip_count') -> $(Stat $r1 'clip_count')"
  Shot 'r75-03-shift-backspace-ripple'
  Chord 29 44
  Start-Sleep -Milliseconds 600
  $r2 = Stats
  ProbeLine $r2 'undo-ripple'

  # ── 3. 中间播放头 Up / Down 两个方向 ──
  Click 900 1302 600
  $u0 = Stats
  Shot 'r75-04-playhead-middle'
  Key @(103) @(103)
  Start-Sleep -Milliseconds 500
  Shot 'r75-05-up-prev-edit'
  Key @(108) @(108)
  Start-Sleep -Milliseconds 500
  Shot 'r75-06-down-next-edit'
  $u1 = Stats

  # ── 4. Q / W 破坏性验证，各跟一次 Ctrl+Z ──
  Click 423 1302 500
  $q0 = Stats
  ProbeLine $q0 'before-q'
  Key @(16) @(16)
  Start-Sleep -Milliseconds 600
  $q1 = Stats
  ProbeLine $q1 'after-q'
  Write-Output "q clips $(Stat $q0 'clip_count') -> $(Stat $q1 'clip_count')"
  Shot 'r75-07-q-delete-left'
  Chord 29 44
  Start-Sleep -Milliseconds 600
  $q2 = Stats
  ProbeLine $q2 'undo-q'

  Click 423 1302 500
  $w0 = Stats
  ProbeLine $w0 'before-w'
  Key @(17) @(17)
  Start-Sleep -Milliseconds 600
  $w1 = Stats
  ProbeLine $w1 'after-w'
  Write-Output "w clips $(Stat $w0 'clip_count') -> $(Stat $w1 'clip_count')"
  Shot 'r75-08-w-delete-right'
  Chord 29 44
  Start-Sleep -Milliseconds 600
  $w2 = Stats
  ProbeLine $w2 'undo-w'

  # ── 5. Ctrl+O / Ctrl+Q 平台行为归档 ──
  $o0 = Stats
  Chord 29 24
  Start-Sleep -Milliseconds 900
  $o1 = Stats
  $dOpen = KeyDelta $o0 $o1 'ctrl-o'
  ProbeLine $o1 'ctrl-o'
  Shot 'r75-09-ctrl-o'
  Key @(2) @(2)
  Start-Sleep -Milliseconds 500
  Shot 'r75-10-back-from-open'

  $qq0 = Stats
  Chord 29 16
  Start-Sleep -Milliseconds 1200
  $qq1 = Stats
  $dQuit = KeyDelta $qq0 $qq1 'ctrl-q'
  ProbeLine $qq1 'ctrl-q'
  Shot 'r75-11-ctrl-q'

  $final = Stats
  AssertNoRuntimeErrors $final
  $summary = @(
    "KEYBOARD75_DONE zoom_in gate=$(StatText $z1 'chord_gate') action=$(StatText $z1 'last_action') chord=$(StatText $z1 'last_chord') spp=$spp0->$spp1->$spp2 zoom_calls=$zoom0->$zoom1->$zoom2 ripple_clips=$(Stat $r0 'clip_count')->$(Stat $r1 'clip_count') q_clips=$(Stat $q0 'clip_count')->$(Stat $q1 'clip_count') w_clips=$(Stat $w0 'clip_count')->$(Stat $w1 'clip_count') ctrl_o_received=$dOpen ctrl_q_received=$dQuit runtime_errors=pass"
    "STATS_BASE $base"
    "STATS_Z0 $z0"
    "STATS_Z1 $z1"
    "STATS_Z2 $z2"
    "STATS_R0 $r0"
    "STATS_R1 $r1"
    "STATS_U0 $u0"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD75_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
