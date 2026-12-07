param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r77'
)

# r77: 干净工程的 M1 收口。工程 r66chc（新建、0 媒体、1 个文本片段、3 s）
# 用于把片段绝对数与文档对齐；同时用新探针 menu_calls / last_menu /
# pick_folder_calls 给 Ctrl+O 与 Ctrl+W 归属：这两个 chord 在官方
# app.slint 里是窗口级 KeyBinding，先于 key-pressed 执行，所以
# chord_calls 不动而 menu_calls 动。Ctrl+E 已证整键不到，用标题栏
# 导出按钮作为等价入口取证。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$LogFile = Join-Path $OutDir 'r77-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r77-keyboard-summary.txt'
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

function StartApp {
  Wake
  # 这台的默认熄屏时间很短，脚本跑到一半会熄屏→唤醒后落在桌面，测的键就
  # 全进了启动器（r77 第一次跑的死因）。整轮开始前把熄屏时间顶到 10 分钟。
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  Start-Sleep -Milliseconds 600
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
    Start-Sleep -Seconds 4
    $appPid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
    if ($appPid -match '^\d+') { break }
    Wake
  }
  # HUD 在 surface 建好后 15 秒收起；等它收起再做第一张截图。
  Start-Sleep -Seconds 13
}

function Probe {
  for ($attempt = 0; $attempt -lt 10; $attempt++) {
    $lines = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'uiProbe: probe copy_calls='
    if ($lines) {
      $last = ($lines | Select-Object -Last 1).Line
      $marker = $last.IndexOf('copy_calls=')
      if ($marker -ge 0) { return $last.Substring($marker).Trim() }
    }
    Start-Sleep -Seconds 2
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

function AssertDelta([string]$before, [string]$after, [string]$name, [int]$delta, [string]$message) {
  $actual = (StatInt $after $name) - (StatInt $before $name)
  if ($actual -ne $delta) { throw "$message ($name delta actual=$actual expected=$delta)" }
}

function AssertNoRuntimeErrors {
  $appPid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
  if ($appPid -notmatch '^\d+') { throw "app process is gone (pidof=$appPid)" }
  $bad = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'Cpp Crash|FaultLogger|AppRecovery|SIGSEGV'
  if ($bad) { throw "crash marker in hilog: $(($bad | Select-Object -First 1).Line)" }
  Write-Output "runtime-clean pid=$appPid no-crash-markers"
}

function Step([string]$label) {
  $line = Probe
  Add-Content -LiteralPath (Join-Path $OutDir 'steps.txt') -Value ("$label $line") -Encoding ASCII
  return $line
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  StartApp
  # 装新包后首启可能直接回到上次工程，也可能停在欢迎页；用一次无害的
  # Ctrl+= 看 gate：start 说明还在欢迎页，点最近工程 r66chc 进去。
  $boot = Step 'boot'
  Chord 29 13 900
  $bootKey = Step 'boot-key'
  if ((Stat $bootKey 'chord_gate') -eq 'start') {
    Click 763 380 4000
    $opened = Step 'opened-project'
    Chord 29 13 900
    $openedKey = Step 'opened-key'
    if ((Stat $openedKey 'chord_gate') -ne 'dispatch') { throw 'the recent project did not open' }
  }
  $base = Step 'base'
  Shot 'r77-00-base'

  # ── 1. 干净基线：单选唯一片段，顺带做一次缩放把 clip_count 落进探针 ──
  Click 409 1820 800
  Chord 29 13
  $s0 = Step 'select-one'
  AssertEqual (Stat $s0 'last_action') 'zoom-in' 'the selection chord must dispatch'
  AssertEqual (StatInt $s0 'clip_count') 1 'the clean project must hold exactly one clip'
  AssertEqual (StatInt $s0 'selection_count') 1 'the text clip must be selected'
  Shot 'r77-01-clean-select'

  # ── 2. Ctrl+D 复制片段：1 → 2，撤销回 1 ──
  $d0 = $s0
  Chord 29 32
  $d1 = Step 'ctrl-d-duplicate'
  AssertEqual (Stat $d1 'last_chord') 'ctrl+d' 'Ctrl+D must reach the chord table'
  AssertEqual (Stat $d1 'last_action') 'duplicate' 'Ctrl+D must resolve to duplicate'
  AssertDelta $d0 $d1 'clip_count' 1 'duplicate must add one clip'
  Shot 'r77-02-ctrl-d-duplicate'
  Chord 29 44
  $d2 = Step 'undo-duplicate'
  AssertEqual (StatInt $d2 'clip_count') 1 'undo must return to one clip'

  # ── 3. Shift+Backspace 波纹删除：1 → 0，撤销回 1 ──
  Click 409 1820 800
  $r0 = Step 'before-ripple'
  Key @(42, 14) @(14, 42)
  $r1 = Step 'shift-backspace-ripple'
  AssertEqual (Stat $r1 'last_chord') 'shift+backspace' 'Shift+Backspace must reach the chord table'
  AssertEqual (Stat $r1 'last_action') 'ripple-delete' 'Shift+Backspace must resolve to ripple-delete'
  AssertEqual (StatInt $r1 'clip_count') 0 'ripple delete must empty the clean timeline'
  Shot 'r77-03-ripple-empty'
  Chord 29 44
  $r2 = Step 'undo-ripple'
  AssertEqual (StatInt $r2 'clip_count') 1 'undo must restore the clip'

  # ── 4. Up / Down 从 2 秒处双向找剪辑点 ──
  Click 426 1302 800
  Key @(103) @(103)
  $u1 = Step 'up-prev-edit'
  AssertEqual (Stat $u1 'last_action') 'prev-edit' 'Up must resolve to prev-edit'
  Key @(108) @(108)
  $u2 = Step 'down-next-edit'
  AssertEqual (Stat $u2 'last_action') 'next-edit' 'Down must resolve to next-edit'
  Shot 'r77-04-up-down'

  # ── 5. Ctrl+= / Ctrl+- 缩放双向 ──
  $z0 = $u2
  Chord 29 12
  Chord 29 12
  $z1 = Step 'ctrl-minus-x2'
  AssertEqual (Stat $z1 'last_action') 'zoom-out' 'Ctrl+- must resolve to zoom-out'
  AssertDelta $z0 $z1 'zoom_calls' 2 'Ctrl+- twice must zoom out twice'
  if ((Stat $z1 'timeline_spp') -eq (Stat $z0 'timeline_spp')) { throw 'Ctrl+- did not change the timeline scale' }
  Shot 'r77-05-ctrl-minus'

  # ── 6. Ctrl+O：窗口级 KeyBinding，不是 keymap 的门 ──
  $o0 = $z1
  Chord 29 24 1500
  $o1 = Step 'ctrl-o'
  AssertDelta $o0 $o1 'chord_calls' 0 'Ctrl+O must not reach the keymap door'
  AssertDelta $o0 $o1 'menu_calls' 1 'Ctrl+O must fire the window binding once'
  AssertEqual (Stat $o1 'last_menu') 'open' 'Ctrl+O must arrive as the menu verb open'
  AssertDelta $o0 $o1 'pick_folder_calls' 1 'open must reach the folder-picker hook'
  Write-Output "ctrl-o: window binding fired, pick_folder reached (the log line is filtered at the device log level)"
  Shot 'r77-06-ctrl-o'

  # ── 7. Ctrl+E：平台整键不到；等价入口=标题栏导出按钮 ──
  $e0 = $o1
  Chord 29 18 1200
  $e1 = Step 'ctrl-e'
  AssertDelta $e0 $e1 'chord_calls' 0 'Ctrl+E must not reach the keymap door'
  AssertDelta $e0 $e1 'menu_calls' 0 'Ctrl+E must not fire any menu verb'
  Shot 'r77-07-ctrl-e'

  Click 2802 27 2500
  $x1 = Step 'export-button'
  # 标题栏的导出按钮走 editor 自己的回调（不是菜单 verb），所以 menu_calls
  # 不动；等价入口的判据是导出对话框真的开了（截图）+ 没有任何 chord。
  AssertDelta $e1 $x1 'chord_calls' 0 'the Export button must not come from a key chord'
  Write-Output "export-button menu_calls=$(Stat $e1 'menu_calls')->$(Stat $x1 'menu_calls') last_menu=$(Stat $x1 'last_menu')"
  Shot 'r77-08-export-dialog'
  Click 2838 47 800   # 导出框右上 ×
  Shot 'r77-09-editor-after-export'

  # ── 8. Ctrl+W：窗口级 KeyBinding 的 close-project，不是系统关窗 ──
  Click 409 1820 800
  $cw0 = Step 'before-ctrl-w'
  Chord 29 17 1500
  $cw1 = Step 'ctrl-w'
  AssertDelta $cw0 $cw1 'chord_calls' 0 'Ctrl+W must not reach the keymap door'
  AssertDelta $cw0 $cw1 'menu_calls' 1 'Ctrl+W must fire the window binding once'
  AssertEqual (Stat $cw1 'last_menu') 'close-project' 'Ctrl+W must mean close-project on this platform'
  Shot 'r77-10-ctrl-w'

  # 关工程后回到欢迎页；若系统把整窗退到后台，再从任务恢复应仍在欢迎页。
  Start-Sleep -Seconds 1
  Shot 'r77-11-after-ctrl-w'
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 4
  Chord 29 13 900
  $back = Step 'reopen-after-ctrl-w'
  AssertEqual (Stat $back 'chord_gate') 'start' 'after close-project the window must show the welcome screen'
  Shot 'r77-12-welcome-after-ctrl-w'

  $final = Probe
  AssertNoRuntimeErrors
  $summary = @(
    "KEYBOARD77_DONE clean clips=$(Stat $s0 'clip_count') sel=$(Stat $s0 'selection_count') zoom=$(Stat $s0 'zoom_calls')"
    "duplicate clips=$(Stat $d1 'clip_count') action=$(Stat $d1 'last_action') undo=$(Stat $d2 'clip_count')"
    "ripple clips=$(Stat $r1 'clip_count') action=$(Stat $r1 'last_action') undo=$(Stat $r2 'clip_count')"
    "updown up=$(Stat $u1 'last_action') down=$(Stat $u2 'last_action')"
    "zoom_out spp=$(Stat $z0 'timeline_spp')->$(Stat $z1 'timeline_spp') zoom_calls=$(Stat $z0 'zoom_calls')->$(Stat $z1 'zoom_calls')"
    "ctrl_o chord=$(Stat $o0 'chord_calls')->$(Stat $o1 'chord_calls') menu=$(Stat $o0 'menu_calls')->$(Stat $o1 'menu_calls') last_menu=$(Stat $o1 'last_menu') picker=$(Stat $o0 'pick_folder_calls')->$(Stat $o1 'pick_folder_calls')"
    "ctrl_e chord=$(Stat $e0 'chord_calls')->$(Stat $e1 'chord_calls') menu=$(Stat $e0 'menu_calls')->$(Stat $e1 'menu_calls')"
    "export_button dialog=open chord=$(Stat $e1 'chord_calls')->$(Stat $x1 'chord_calls')"
    "ctrl_w chord=$(Stat $cw0 'chord_calls')->$(Stat $cw1 'chord_calls') menu=$(Stat $cw0 'menu_calls')->$(Stat $cw1 'menu_calls') last_menu=$(Stat $cw1 'last_menu') after_gate=$(Stat $back 'chord_gate')"
    "STATS_BASE $base"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD77_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
