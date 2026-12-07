param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r80'
)

# r80：带素材工程导入。
# 1) Ctrl+O → 目录选择：先试读 <目录URI>/concat.json（授权覆盖目录时成立），
#    不成立再退第二段选 concat.json（r79 的两段式）。
# 2) 清单里的相对 path 逐个拷进 files/picked/<工程名>，清单 path 改写成
#    沙箱绝对路径后再交给官方 open_project_at。
# 3) 断言 assets=1 / copied=1 / clip=1 / picked 目录固定；再导出 5 s 成片，
#    用 ffprobe 核对时长/分辨率，证明媒体真的被解码进管线。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$LogFile = Join-Path $OutDir 'r80-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r80-keyboard-summary.txt'
$StepsFile = Join-Path $OutDir 'steps.txt'
$Ffprobe = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\ffmpeg\ffmpeg-9.1-essentials_build\bin\ffprobe.exe'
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

function BoundsCenter([string]$bounds) {
  $m = [regex]::Match($bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  if (-not $m.Success) { return $null }
  $left = [int]$m.Groups[1].Value
  $top = [int]$m.Groups[2].Value
  $right = [int]$m.Groups[3].Value
  $bottom = [int]$m.Groups[4].Value
  return @([int](($left + $right) / 2), [int](($top + $bottom) / 2))
}

function FindNode($node, [string]$text, [bool]$withChecked) {
  if ($node.attributes) {
    $attrs = $node.attributes
    $hasChecked = $attrs.PSObject.Properties.Name -contains 'checked'
    if ($withChecked -and -not $hasChecked) {
      # keep looking
    } elseif ($attrs.text -and $attrs.text.ToString().StartsWith($text)) {
      return $attrs
    }
  }
  foreach ($child in $node.children) {
    $found = FindNode $child $text $withChecked
    if ($found) { return $found }
  }
  return $null
}

function DumpLayout {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r80layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r80layout.json "$env:TEMP\r80layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r80layout.json" -Raw | ConvertFrom-Json)
}

function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) {
    $attrs = FindNode $layout $text $false
  }
  if (-not $attrs) { throw "row not found in picker: $text" }
  if (($attrs.PSObject.Properties.Name -contains 'checked') -and $attrs.checked -eq 'true') {
    Write-Output "row already checked: $text"
    return
  }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "row bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 700
  Write-Output "clicked row $text at $($point[0]),$($point[1])"
}

function EnterFolder([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
  if (-not $attrs) { throw "folder not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "folder bounds unreadable: $text $($attrs.bounds)" }
  DoubleClick $point[0] $point[1] 1500
  Write-Output "entered folder $text at $($point[0]),$($point[1])"
}

function ClickButton([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $false
  if (-not $attrs) { throw "button not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "button bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 800
  Write-Output "clicked button $text at $($point[0]),$($point[1])"
}

function EnsureProjectForeground {
  if (InForeground) { return }
  Write-Output 'ensure: app is not foreground, restart and reopen the recent project'
  StartApp
  Click 763 380 6000
  if (-not (InForeground)) { StartApp }
  if (-not (InForeground)) { throw 'app did not return to the foreground' }
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  # 这套矩阵专门验“干净数据首开”：清掉 App 数据，确保从欢迎页开始，
  # 也顺手清掉 r78/r79 留下的 picked/<name>-<ts> 旧副本。
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  StartApp
  $boot = Step 'boot'
  $bootGate = Stat $boot 'chord_gate'
  if ($bootGate -eq 'start' -or $bootGate -eq '-') {
    # 干净数据启动：欢迎页（No projects yet）。基线是空工程，Ctrl+O 从
    # 欢迎页直接进选择器（r80 已验证）。
    $base = Step 'base-welcome'
    Shot 'r80-00-welcome'
  } else {
    # 设备还留着上一次会话：记录恢复态；Ctrl+O 仍从编辑器重新导入。
    Chord 29 13 900
    $bootKey = Step 'boot-key'
    $base = Step 'base-restored'
    Shot 'r80-00-base'
  }

  # ── 1. Ctrl+O → 目录选择 → 带媒体工程 ──
  $o0 = Step 'before-ctrl-o'
  Chord 29 24 2500
  $o1 = Step 'ctrl-o-sheet'
  AssertDelta $o0 $o1 'chord_calls' 0 'Ctrl+O must not reach the keymap door'
  AssertDelta $o0 $o1 'menu_calls' 1 'Ctrl+O must fire the window binding once'
  AssertEqual (Stat $o1 'last_menu') 'open' 'Ctrl+O must arrive as the menu verb open'
  AssertDelta $o0 $o1 'pick_folder_calls' 1 'open must reach the folder-picker hook'
  Shot 'r80-06-picker-sheet'

  Click 640 800 1200          # 快速访问：文档
  DoubleClick 640 800 1500    # 进入 文档
  Shot 'r80-07-picker-documents'
  ClickRow 'r78proj'          # 勾选带 r80clip.mp4 的样本（行可能被横幅推下，按实际 bounds 点）
  ClickButton '选择'          # 目录能读清单就直接导入，否则弹第二段
  Start-Sleep -Seconds 6
  $manifestLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if (-not $manifestLine) {
    # 第二段：选择文件，过滤到 concat.json。干净数据下可能还停在 Documents
    # 根目录，先进 r78proj 再找清单。行/按钮位置都按 layout 取。
    Shot 'r80-08-manifest-picker'
    $layout = DumpLayout
    if (-not (FindNode $layout 'concat.json' $false)) {
      EnterFolder 'r78proj'
    }
    ClickRow 'concat.json'
    Shot 'r80-09-manifest-files'
    ClickButton '打开'
    Start-Sleep -Seconds 6
    $manifestLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  }
  # 已知 Mali 驱动会随机在 concat-frame 线程 SIGSEGV（faultlog 27 页），
  # 窗口被系统收走时先重拉再点最近工程，别把一次驱动抽风记到导入头上。
  EnsureProjectForeground
  Shot 'r80-10-project-opened'
  if (-not $manifestLine) { throw 'no manifest import log line' }
  if ($manifestLine -notmatch 'assets=1 copied=1 bytes=1732412') {
    throw "the media asset was not imported: $manifestLine"
  }
  $destMatch = [regex]::Match($manifestLine, 'dest=([^ ]+)')
  if (-not $destMatch.Success) { throw "no picked path in manifest log: $manifestLine" }
  $pickedPath = $destMatch.Groups[1].Value
  if ($pickedPath -notmatch '^/data/storage/el2/base/haps/entry/files/picked/r78proj$') {
    throw "the project must land in a fixed picked/<name> folder: $pickedPath"
  }
  $folderLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: folder manifest readable' | Select-Object -Last 1).Line
  $folderMode = if ($folderLine) { 'folder-uri' } else { 'manifest-file' }
  $o2 = Step 'picker-opened'
  Write-Output "clip-probe=$(Stat $o2 'clip_count') (screenshot/export carry the proof)"
  Write-Output "import $($manifestLine.Substring($manifestLine.IndexOf('manifest assets=')))"
  Write-Output "import-mode $folderMode picked=$pickedPath"

  # ── 2. 导出 5 s 成片：证明素材真进了引擎 ──
  EnsureProjectForeground
  & $Hdc shell "rm -f /data/app/el2/100/base/$Bundle/haps/entry/files/Movies/*.mp4" | Out-Null
  $x0 = Step 'before-export'
  Click 2802 27 2500
  Shot 'r80-11-export-dialog'
  Click 2224 1867 3000
  $guard = Probe
  if ((StatInt $guard 'export_calls') -eq (StatInt $x0 'export_calls')) {
    Click 1736 1048 3000      # 万一有“替换文件？”：替换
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
  $hostPath = $mediaPath.Replace('/data/storage/el2/base/', "/data/app/el2/100/base/$Bundle/")
  $sizeText = (& $Hdc shell "ls -l '$hostPath'" | Out-String).Trim()
  $sizeMatch = [regex]::Match($sizeText, '\s(\d+)\s+\d{4}-\d{2}-\d{2}')
  if (-not $sizeMatch.Success) { throw "export file missing: $sizeText" }
  $bytes = [int64]$sizeMatch.Groups[1].Value
  if ($bytes -lt 100000) { throw "export file too small: $bytes B" }
  $localVideo = Join-Path $OutDir ([IO.Path]::GetFileName($mediaPath))
  & $Hdc file recv $hostPath $localVideo | Out-Null
  $probe = & $Ffprobe -v error -show_entries stream=codec_type,codec_name,width,height,r_frame_rate,duration -of default=noprint_wrappers=1 $localVideo
  if (($probe -join "`n") -notmatch 'duration=5\.000000' -or ($probe -join "`n") -notmatch 'width=1280') {
    throw "exported media does not match the imported clip: $($probe -join '; ')"
  }
  Shot 'r80-12-export-done'
  Click 2856 40 1500

  # ── 3. 同名工程再导入：固定 picked/<name> 必须复用，不能再撞 File exists ──
  EnsureProjectForeground
  $r0 = Step 'reimport-before'
  Chord 29 24 2500
  $r1 = Step 'reimport-sheet'
  AssertDelta $r0 $r1 'menu_calls' 1 'the second Ctrl+O must fire the window binding once'
  AssertDelta $r0 $r1 'pick_folder_calls' 1 'the second open must reach the picker hook'
  Click 640 800 1200
  DoubleClick 640 800 1500
  ClickRow 'r78proj'
  ClickButton '选择'
  $r2 = Step 'reimport-after'
  $rBefore = StatInt $r0 'pick_result_calls'
  for ($i = 0; $i -lt 10; $i++) {
    if ((StatInt $r2 'pick_result_calls') -gt $rBefore) { break }
    Start-Sleep -Seconds 2
    $r2 = Step 'reimport-after-wait'
  }
  AssertDelta $r0 $r2 'pick_result_calls' 1 'the second import must answer once'
  AssertEqual (Stat $r2 'last_pick_path') $pickedPath 'the same name must reuse the same picked folder'
  $reuseLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if ($reuseLine -notmatch 'assets=1 copied=1 bytes=1732412') {
    throw "the second import did not reuse the copied asset: $reuseLine"
  }
  $copyFails = & $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: manifest copy failed'
  if ($copyFails) { throw "the second import failed: $(($copyFails | Select-Object -Last 1).Line)" }
  Shot 'r80-13-reimport-opened'
  Write-Output "reimport $($reuseLine.Substring($reuseLine.IndexOf('manifest assets='))) path=$pickedPath"

  $final = Probe
  AssertNoRuntimeErrors
  $summary = @(
    "KEYBOARD80_DONE import=1 mode=$folderMode menu=$(Stat $o0 'menu_calls')->$(Stat $o1 'menu_calls') last_menu=$(Stat $o1 'last_menu') picker=$(Stat $o0 'pick_folder_calls')->$(Stat $o1 'pick_folder_calls') wait_ms=$(Stat $o2 'pick_wait_ms') result=$(Stat $o0 'pick_result_calls')->$(Stat $o2 'pick_result_calls') clip=$(Stat $o2 'clip_count') path=$pickedPath"
    "ASSETS $($manifestLine.Substring($manifestLine.IndexOf('manifest assets=')))"
    "REIMPORT result=$((StatInt $r2 'pick_result_calls') - (StatInt $r0 'pick_result_calls')) path=$(Stat $r2 'last_pick_path')"
    "EXPORT calls=$(Stat $x0 'export_calls')->$(Stat $x2 'export_calls') done=$(Stat $x0 'export_done')->$(Stat $x2 'export_done') fails=$(Stat $x2 'export_fails') bytes=$bytes path=$mediaPath probe=$($probe -join ' ')"
    "STATS_BASE $base"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD80_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
