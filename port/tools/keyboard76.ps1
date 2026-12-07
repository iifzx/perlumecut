param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r76'
)

# r76: 键盘矩阵收口。探针从系统日志（uiProbe: probe …）读，不再依赖 HUD 的
# 无障碍文本：HUD 15 秒后自动隐藏，熄屏时整棵树读不到（r75 的死因）。
# 覆盖：Ctrl+=/- 缩放、Shift+Backspace 波纹删除、Q/W 修剪、Up/Down 跳剪辑点、
# Ctrl+E/W/O 的平台归属。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$LogFile = Join-Path $OutDir 'r76-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r76-keyboard-summary.txt'
Start-Transcript -Path $LogFile -Force | Out-Null

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}

function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}

function Key([int[]]$downs, [int[]]$ups, [int]$wait = 1000) {
  $args = @('-K')
  foreach ($code in $downs) { $args += @('-d', [string]$code, '-i', '60') }
  foreach ($code in $ups) { $args += @('-u', [string]$code, '-i', '60') }
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds $wait
}

function Chord([int]$modifier, [int]$code, [int]$wait = 1000) {
  Key @($modifier, $code) @($code, $modifier) $wait
}

function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}

# HUD 15 秒后自动收起；那个显示热区落在时间线地板上，一点就清掉选中，所以整轮
# 不再碰它。探针改从 hilog 读，截图是干净的产品视角。
function StartApp {
  Wake
  & $Hdc shell aa force-stop $Bundle | Out-Null
  Start-Sleep -Milliseconds 600
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
    Start-Sleep -Seconds 4
    $appPid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
    if ($appPid -match '^\d+') { break }
    Wake
  }
  Start-Sleep -Seconds 5
}

function Probe {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    $lines = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'uiProbe: probe copy_calls='
    if ($lines) {
      $last = ($lines | Select-Object -Last 1).Line
      $marker = $last.IndexOf('copy_calls=')
      if ($marker -ge 0) { return $last.Substring($marker).Trim() }
    }
    Start-Sleep -Milliseconds 1200
  }
  throw 'probe unavailable'
}

function Stat([string]$line, [string]$name) {
  $match = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $match.Success) { throw "missing stat $name in: $line" }
  return $match.Groups[1].Value
}

function StatInt([string]$line, [string]$name) { return [int64](Stat $line $name) }

function AssertEqual($actual, $expected, [string]$message) {
  if ($actual -ne $expected) { throw "$message (actual=$actual expected=$expected)" }
}

function ProbeIme {
  $lines = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'uiProbe: ime_requests='
  if (-not $lines) { throw 'ime probe unavailable' }
  $last = ($lines | Select-Object -Last 1).Line
  $marker = $last.IndexOf('ime_requests=')
  return $last.Substring($marker).Trim()
}

function AssertNoRuntimeErrors {
  # 这一版的 uiStats 里没有 input_errors 字段，改看崩溃痕迹：进程还在、hilog 里
  # 没有本轮产生的 crash / fault 记录。
  $appPid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
  if ($appPid -notmatch '^\d+') { throw "app process is gone (pidof=$appPid)" }
  $bad = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'Cpp Crash|FaultLogger|AppRecovery|SIGSEGV'
  if ($bad) { throw "crash marker in hilog: $(($bad | Select-Object -First 1).Line)" }
  Write-Output "runtime-clean pid=$appPid no-crash-markers"
}

function Step([string]$label) {
  $line = Probe
  Write-Output ("$label " + $line)
  return $line
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  StartApp
  # 打开最近工程。
  Click 759 440 3000
  $base = Step 'base'
  Shot 'r76-00-base'

  # ── 1. 时间线缩放：Ctrl+= / Ctrl+- ──
  $z0 = $base
  Chord 29 13
  Chord 29 13
  $z1 = Step 'ctrl-equal-x2'
  AssertEqual (Stat $z1 'last_chord') 'ctrl+=' 'Ctrl+= must reach the chord table'
  AssertEqual (Stat $z1 'last_action') 'zoom-in' 'Ctrl+= must resolve to zoom-in'
  AssertEqual (Stat $z1 'chord_gate') 'dispatch' 'Ctrl+= must dispatch'
  AssertEqual ((StatInt $z1 'zoom_calls') - (StatInt $z0 'zoom_calls')) 2 'zoom must run twice'
  $spp1 = Stat $z1 'timeline_spp'
  if ($spp1 -eq (Stat $z0 'timeline_spp')) { throw 'Ctrl+= did not change the timeline scale' }
  Shot 'r76-01-ctrl-equal-zoom-in'

  Chord 29 12
  Chord 29 12
  $z2 = Step 'ctrl-minus-x2'
  AssertEqual (Stat $z2 'last_chord') 'ctrl+-' 'Ctrl+- must reach the chord table'
  AssertEqual (Stat $z2 'last_action') 'zoom-out' 'Ctrl+- must resolve to zoom-out'
  AssertEqual (Stat $z2 'chord_gate') 'dispatch' 'Ctrl+- must dispatch'
  AssertEqual ((StatInt $z2 'zoom_calls') - (StatInt $z1 'zoom_calls')) 2 'unzoom must run twice'
  if ((Stat $z2 'timeline_spp') -eq $spp1) { throw 'Ctrl+- did not change the timeline scale' }
  Shot 'r76-02-ctrl-minus-zoom-out'

  # ── 2. 单选一个片段后 Shift+Backspace：波纹删除 ──
  # 选中证据按片段数增量判：删除发生在播放头所在的片段上，选中与否都看得见动作。
  Click 430 1435 800       # 第 3 轨第二个文本片段（避开片段接缝）
  $r0 = Step 'select-one'
  Key @(42, 14) @(14, 42)
  $r1 = Step 'shift-backspace'
  AssertEqual (Stat $r1 'last_chord') 'shift+backspace' 'Shift+Backspace must reach the chord table'
  AssertEqual (Stat $r1 'last_action') 'ripple-delete' 'Shift+Backspace must resolve to ripple-delete'
  AssertEqual (Stat $r1 'chord_gate') 'dispatch' 'Shift+Backspace must dispatch'
  AssertEqual ((StatInt $r0 'clip_count') - (StatInt $r1 'clip_count')) 1 'ripple delete must remove one clip'
  Shot 'r76-03-shift-backspace-ripple'
  Chord 29 44
  $r2 = Step 'undo-ripple'
  AssertEqual (StatInt $r2 'clip_count') (StatInt $r0 'clip_count') 'undo must restore the clip'

  # ── 3. 中间播放头：Up / Down 两个方向 ──
  Click 1000 1302 800      # 标尺上点一下，播放头落在中段
  Shot 'r76-04-playhead-middle'
  Key @(103) @(103)
  $u1 = Step 'up-prev-edit'
  Shot 'r76-05-up-prev-edit'
  Key @(108) @(108)
  $u2 = Step 'down-next-edit'
  Shot 'r76-06-down-next-edit'
  AssertEqual (Stat $u1 'last_chord') 'up' 'Up must reach the chord table'
  AssertEqual (Stat $u1 'last_action') 'prev-edit' 'Up must resolve to prev-edit'
  AssertEqual (Stat $u1 'chord_gate') 'dispatch' 'Up must dispatch'
  AssertEqual (Stat $u2 'last_chord') 'down' 'Down must reach the chord table'
  AssertEqual (Stat $u2 'last_action') 'next-edit' 'Down must resolve to next-edit'
  AssertEqual (Stat $u2 'chord_gate') 'dispatch' 'Down must dispatch'

  # ── 4. Q / W：修剪左右，各跟一次撤销 ──
  Click 430 1435 800
  $q0 = Step 'before-q'
  Key @(16) @(16)
  $q1 = Step 'q-delete-left'
  AssertEqual (Stat $q1 'last_chord') 'q' 'Q must reach the chord table'
  AssertEqual (Stat $q1 'last_action') 'delete-left' 'Q must resolve to delete-left'
  AssertEqual (Stat $q1 'chord_gate') 'dispatch' 'Q must dispatch'
  Shot 'r76-07-q-delete-left'
  Chord 29 44
  $q2 = Step 'undo-q'

  Click 430 1435 800
  $w0 = Step 'before-w'
  Key @(17) @(17)
  $w1 = Step 'w-delete-right'
  AssertEqual (Stat $w1 'last_chord') 'w' 'W must reach the chord table'
  AssertEqual (Stat $w1 'last_action') 'delete-right' 'W must resolve to delete-right'
  AssertEqual (Stat $w1 'chord_gate') 'dispatch' 'W must dispatch'
  Shot 'r76-08-w-delete-right'
  Chord 29 44
  $w2 = Step 'undo-w'

  # ── 5. Ctrl+E / Ctrl+W：平台归属（量增量，不猜结论）──
  $e0 = $w2
  Chord 29 18 1200
  $e1 = Step 'ctrl-e'
  Write-Output "ctrl-e chord_calls $(StatInt $e0 'chord_calls') -> $(StatInt $e1 'chord_calls')"
  Shot 'r76-09-ctrl-e'

  $cw0 = $e1
  Chord 29 17 1200
  $cw1 = Step 'ctrl-w'
  Write-Output "ctrl-w chord_calls $(StatInt $cw0 'chord_calls') -> $(StatInt $cw1 'chord_calls')"
  Shot 'r76-10-ctrl-w'

  # ── 6. Ctrl+O：导入面板，Esc 收回 ──
  $o0 = $cw1
  Chord 29 24 1500
  $o1 = Step 'ctrl-o'
  Write-Output "ctrl-o chord_calls $(StatInt $o0 'chord_calls') -> $(StatInt $o1 'chord_calls')"
  Shot 'r76-11-ctrl-o'
  Key @(1) @(1) 1200
  $o2 = Step 'back-from-open'
  Shot 'r76-12-back-from-open'

  $final = Probe
  AssertNoRuntimeErrors
  $summary = @(
    "KEYBOARD76_DONE zoom_in chord=$(Stat $z1 'last_chord') action=$(Stat $z1 'last_action') spp=$(Stat $z0 'timeline_spp')->$(Stat $z1 'timeline_spp') zoom_calls=$(Stat $z0 'zoom_calls')->$(Stat $z1 'zoom_calls')"
    "zoom_out chord=$(Stat $z2 'last_chord') action=$(Stat $z2 'last_action') spp=$spp1->$(Stat $z2 'timeline_spp')"
    "ripple clips=$(Stat $r0 'clip_count')->$(Stat $r1 'clip_count') sel=$(Stat $r0 'selection_count') undo=$(Stat $r2 'clip_count')"
    "up chord=$(Stat $u1 'last_chord') action=$(Stat $u1 'last_action') down chord=$(Stat $u2 'last_chord') action=$(Stat $u2 'last_action')"
    "q chord=$(Stat $q1 'last_chord') action=$(Stat $q1 'last_action') clips=$(Stat $q0 'clip_count')->$(Stat $q1 'clip_count')"
    "w chord=$(Stat $w1 'last_chord') action=$(Stat $w1 'last_action') clips=$(Stat $w0 'clip_count')->$(Stat $w1 'clip_count')"
    "ctrl_e chord_calls=$(Stat $e0 'chord_calls')->$(Stat $e1 'chord_calls')"
    "ctrl_w chord_calls=$(Stat $cw0 'chord_calls')->$(Stat $cw1 'chord_calls')"
    "ctrl_o chord_calls=$(Stat $o0 'chord_calls')->$(Stat $o1 'chord_calls')"
    "STATS_BASE $base"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD76_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}

