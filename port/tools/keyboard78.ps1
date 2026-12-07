param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r78'
)

# r78: U2.1 平台选择器桥 + 真实导出落盘。
# 1) Ctrl+O → 官方窗口级 KeyBinding → platform_ohos::pick_folder → ArkTS
#    DocumentViewPicker（系统 sheet）→ 选中目录回传 file://docs URI；
#    目录复制进沙箱这一步在 OHOS 上被 API 挡住（fileIo 的 copyDir/listFile
#    只收沙箱路径），本轮只取证到"选择器返回 URI、Rust 收到回信"。
# 2) 标题栏导出 → 导出对话框 → 导出 → 文件写进沙箱 Movies，探针
#    export_calls/export_done/last_export_path 与设备文件大小对账。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$LogFile = Join-Path $OutDir 'r78-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r78-keyboard-summary.txt'
$StepsFile = Join-Path $OutDir 'steps.txt'
if (Test-Path -LiteralPath $StepsFile) { Remove-Item -LiteralPath $StepsFile -Force }
Start-Transcript -Path $LogFile -Force | Out-Null

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}

function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}

function DoubleClick([int]$x, [int]$y, [int]$wait = 1200) {
  & $Hdc shell uitest uiInput doubleClick $x $y | Out-Null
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

function InForeground {
  $dump = & $Hdc shell 'aa dump -a' 2>&1 | Out-String
  $at = $dump.IndexOf('com.concutharmony.editor')
  if ($at -lt 0) { return $false }
  $tail = $dump.Substring($at)
  $state = [regex]::Match($tail, 'state #(\w+)')
  return ($state.Success -and $state.Groups[1].Value -eq 'FOREGROUND')
}

function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  # 已经在前台就直接用：反复 force-stop/立即 start 在 r78 上出现过进程
  # 起来 20 秒就被系统收走（pid 消失、任务栈没有它，无 crash 标记）。
  $appPid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
  if ($appPid -notmatch '^\d+') {
    & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
    Start-Sleep -Seconds 4
  }
  for ($attempt = 0; $attempt -lt 6; $attempt++) {
    if (InForeground) { break }
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 3
  }
  if (-not (InForeground)) { throw 'the app would not come to the foreground' }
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
  Add-Content -LiteralPath $StepsFile -Value ("$label $line") -Encoding ASCII
  return $line
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  # 冷启动：上一轮可能把导出对话框留在“已完成”，脚本要的是确定性初态。
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  StartApp
  $boot = Step 'boot'
  Chord 29 13 900
  $bootKey = Step 'boot-key'
  if ((Stat $bootKey 'chord_gate') -eq 'start') {
    # 点最近工程偶发 SIGSEGV（docs/67 §六，进程直接消失、无 crash 标记给到
    # 脚本）；这里以 pid 为准，崩了就重新拉起再点，最多三次。
    $openedKey = ''
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
      $alive = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
      if ($alive -notmatch '^\d+') { StartApp }
      Click 763 380 5000
      Chord 29 13 900
      $openedKey = Step 'opened-key'
      if ((Stat $openedKey 'chord_gate') -eq 'dispatch') { break }
    }
    if ((Stat $openedKey 'chord_gate') -ne 'dispatch') { throw 'the recent project did not open' }
  }
  $base = Step 'base'
  Shot 'r78-00-base'

  # ── 1. 导出落盘：标题栏导出 → 导出对话框 → 导出 ──
  # 先清掉同名产物，免掉“替换文件？”确认（r78 第一次跑就卡在这里：
  # 导出按钮变灰、确认弹窗在等，export_calls 一直是 0）。
  & $Hdc shell "rm -f /data/app/el2/100/base/$Bundle/haps/entry/files/Movies/*.mp4" | Out-Null
  $x0 = Step 'before-export'
  Click 2802 27 2500
  Shot 'r78-04-export-dialog'
  Click 2224 1867 3000        # 导出
  $guard = Probe
  if ((StatInt $guard 'export_calls') -eq (StatInt $x0 'export_calls')) {
    Click 1736 1048 3000      # 万一仍有“替换文件？”：替换
  }
  $x1 = Step 'export-started'
  AssertDelta $x0 $x1 'export_calls' 1 'the export must begin once'
  for ($i = 0; $i -lt 36; $i++) {
    $x2 = Probe
    if ((StatInt $x2 'export_done') -gt (StatInt $x0 'export_done')) { break }
    Start-Sleep -Seconds 5
  }
  $x2 = Step 'export-finished'
  AssertDelta $x0 $x2 'export_done' 1 'the export must finish without a failure'
  AssertDelta $x0 $x2 'export_fails' 0 'the export must not report a failure'
  $mediaPath = Stat $x2 'last_export_path'
  if ($mediaPath -notmatch '^/data/storage/el2/base/haps/entry/files/Movies/.+\.mp4$') {
    throw "unexpected export path: $mediaPath"
  }
  # 探针里是应用视角的 /data/storage/el2/base，shell 侧要走 /data/app/el2/100/base。
  $hostPath = $mediaPath.Replace('/data/storage/el2/base/', "/data/app/el2/100/base/$Bundle/")
  $sizeText = (& $Hdc shell "ls -l '$hostPath'" | Out-String).Trim()
  $sizeMatch = [regex]::Match($sizeText, '\s(\d+)\s+\d{4}-\d{2}-\d{2}')
  if (-not $sizeMatch.Success) { throw "export file missing: $sizeText" }
  $bytes = [int64]$sizeMatch.Groups[1].Value
  if ($bytes -lt 10000) { throw "export file too small: $bytes B" }
  & $Hdc file recv $hostPath (Join-Path $OutDir 'r66chc.mp4') | Out-Null
  Shot 'r78-05-export-done'
  # 导出完成后官方 sheet 停在“已导出”，先关掉，后面 Ctrl+O 才在编辑器上。
  Click 2856 40 1500

  # ── 2. Ctrl+O：窗口绑定 → pick_folder → ArkTS 选择器 sheet ──
  $o0 = Step 'before-ctrl-o'
  Chord 29 24 2500
  $o1 = Step 'ctrl-o-sheet'
  AssertDelta $o0 $o1 'chord_calls' 0 'Ctrl+O must not reach the keymap door'
  AssertDelta $o0 $o1 'menu_calls' 1 'Ctrl+O must fire the window binding once'
  AssertEqual (Stat $o1 'last_menu') 'open' 'Ctrl+O must arrive as the menu verb open'
  AssertDelta $o0 $o1 'pick_folder_calls' 1 'open must reach the folder-picker hook'
  Shot 'r78-06-picker-sheet'

  # 第一段：目录选择 文档 → r78proj。目录落不进沙箱（fileIo 目录接口
  # 只收沙箱路径），ArkTS 自动退化到第二段：选工程清单 concat.json。
  Click 640 800 1200          # 快速访问：文档
  DoubleClick 640 800 1500    # 进入 文档
  Shot 'r78-07-picker-documents'
  Click 555 592 800           # 勾选 r78proj 行
  Click 2254 1611 6000        # 选择 → 第二阶段弹出
  $mid = Probe
  Shot 'r78-08-manifest-picker'
  # 第二段：选择器记住了上一次的位置（r78proj），直接勾清单再“打开”。
  # 首次打开会有一条“安全访问文件”横幅把行往下推，先点横幅的 ×。
  Click 2320 448 600
  Click 555 448 800           # 勾选 concat.json
  Shot 'r78-09-manifest-files'
  Click 2254 1611 8000        # 打开
  $o2 = Step 'picker-opened'
  Shot 'r78-10-project-opened'
  if ((StatInt $o2 'pick_wait_ms') -lt 2000) { throw 'the picker did not report a wait' }
  AssertDelta $mid $o2 'pick_result_calls' 1 'the manifest pick must reach the hook with a path'
  $pickedPath = Stat $o2 'last_pick_path'
  if ($pickedPath -notmatch '/files/picked/.+') { throw "the project was not copied into the sandbox: $pickedPath" }
  AssertEqual (StatInt $o2 'clip_count') 1 'the external project must open with its one clip'
  $uriLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: picker chose' | Select-Object -Last 2)
  $manifestLine = ($uriLine | Select-Object -Last 1).Line
  if ($manifestLine -notmatch 'concat\.json') { throw "the manifest picker did not return concat.json: $manifestLine" }
  Write-Output "picker-path $pickedPath"
  Write-Output "manifest $($manifestLine.Substring($manifestLine.IndexOf('picker chose')))"

  $final = Probe
  AssertNoRuntimeErrors
  $summary = @(
    "KEYBOARD78_DONE picker menu=$(Stat $o0 'menu_calls')->$(Stat $o1 'menu_calls') last_menu=$(Stat $o1 'last_menu') picker=$(Stat $o0 'pick_folder_calls')->$(Stat $o1 'pick_folder_calls') wait_ms=$(Stat $o2 'pick_wait_ms') result=$(Stat $o1 'pick_result_calls')->$(Stat $o2 'pick_result_calls') clip=$(Stat $o2 'clip_count') path=$pickedPath"
    "export calls=$(Stat $x0 'export_calls')->$(Stat $x2 'export_calls') done=$(Stat $x0 'export_done')->$(Stat $x2 'export_done') fails=$(Stat $x2 'export_fails') bytes=$bytes path=$mediaPath"
    "STATS_BASE $base"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD78_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
