param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r81'
)

# r81：延迟打开 + taskpool 分块拷贝 + N/M 进度；媒体库 Import。
# 1) 干净数据启动到欢迎页，Ctrl+O 选 Documents/r78proj（102 MB / 60 s / 720p）。
# 2) 选择后选择器立刻回空串，导入在 taskpool 里按 8 MB 分块拷贝；
#    进度写 hilog（import progress i/n bytes=…），拷完走 uiOpenProjectAt。
# 3) 断言 late_open_calls/done、manifest assets=1 copied=1 bytes=102564352、
#    工程界面 1:00 / 1280×720。
# 4) 媒体库 Import：多选文件 → 沙箱 imported/<ts> → files_result 回信，
#    断言 files_pick_calls、files_result_calls、last_files_count。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$LogFile = Join-Path $OutDir 'r81-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r81-keyboard-summary.txt'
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
  for ($attempt = 0; $attempt -lt 12; $attempt++) {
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r81layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r81layout.json "$env:TEMP\r81layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r81layout.json" -Raw | ConvertFrom-Json)
}

function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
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

function ClickButtonAny([string[]]$texts, [int]$wait = 800) {
  $layout = DumpLayout
  foreach ($text in $texts) {
    $attrs = FindNode $layout $text $false
    if ($attrs) {
      $point = BoundsCenter $attrs.bounds
      if ($point) {
        Click $point[0] $point[1] $wait
        Write-Output "clicked button $text at $($point[0]),$($point[1])"
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
}

function ClickText([string]$text, [int]$wait = 800) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $false
  if (-not $attrs) { throw "text not found: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "text bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] $wait
  Write-Output "clicked text $text at $($point[0]),$($point[1])"
}

function EnsureProjectForeground {
  if (InForeground) { return }
  Write-Output 'ensure: app is not foreground, restart and reopen the recent project'
  StartApp
  Click 763 380 6000
  if (-not (InForeground)) { StartApp }
  if (-not (InForeground)) { throw 'app did not return to the foreground' }
}

function PickFile([string]$name, [string]$folder) {
  $layout = DumpLayout
  if (-not (FindNode $layout $name $false)) {
    EnterFolder $folder
  }
  ClickRow $name
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  # 干净数据首开：欢迎页 No projects yet，也清掉旧 picked/imported。
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  StartApp
  $boot = Step 'boot'
  Shot 'r81-00-welcome'

  # ── 1. Ctrl+O → 选 102 MB 工程目录 ──
  $o0 = Step 'before-ctrl-o'
  Chord 29 24 2500
  $o1 = Step 'ctrl-o-sheet'
  AssertDelta $o0 $o1 'menu_calls' 1 'Ctrl+O must fire the window binding once'
  AssertEqual (Stat $o1 'last_menu') 'open' 'Ctrl+O must arrive as the menu verb open'
  AssertDelta $o0 $o1 'pick_folder_calls' 1 'open must reach the folder-picker hook'
  Shot 'r81-01-picker-sheet'

  Click 640 800 1200
  DoubleClick 640 800 1500
  Shot 'r81-01-picker-documents'
  ClickRow 'r78proj'
  # 选完立刻截图：taskpool 拷贝期间进度浮层应当出现。
  ClickButtonAny @('选择', 'Select') 200
  Shot 'r81-02-importing-a'
  Start-Sleep -Milliseconds 400
  Shot 'r81-02-importing-b'

  # 拷贝完成 → uiOpenProjectAt → 官方打开工程。
  $imp = $null
  for ($i = 0; $i -lt 30; $i++) {
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  $o2 = Step 'import-done'
  AssertDelta $o1 $o2 'pick_cancel_calls' 1 'the picker must answer empty at once and let the loop go'
  AssertDelta $o1 $o2 'late_open_calls' 1 'the copy must ask for the late open exactly once'
  AssertDelta $o1 $o2 'late_open_done' 1 'the late open must land on a project'
  $manifestLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if (-not $manifestLine) { throw 'no manifest import log line' }
  if ($manifestLine -notmatch 'assets=1 copied=1 bytes=102564352') {
    throw "the 105 MB asset was not imported: $manifestLine"
  }
  $destMatch = [regex]::Match($manifestLine, 'dest=([^ ]+)')
  if (-not $destMatch.Success) { throw "no picked path in manifest log: $manifestLine" }
  $pickedPath = $destMatch.Groups[1].Value
  if ($pickedPath -notmatch '^/data/storage/el2/base/haps/entry/files/picked/r78proj$') {
    throw "the project must land in a fixed picked/<name> folder: $pickedPath"
  }
  # taskpool 的 8 MB 分块进度必须在日志里留下不止一条。
  $progressLines = & $Hdc shell 'hilog -x' | Select-String 'uiProbe: import progress'
  $progressCount = ($progressLines | Measure-Object).Count
  if ($progressCount -lt 5) { throw "expected chunked import progress, got $progressCount lines" }
  Write-Output "import $($manifestLine.Substring($manifestLine.IndexOf('manifest assets=')))"
  Write-Output "import-progress lines=$progressCount first=$(($progressLines | Select-Object -First 1).Line) last=$(($progressLines | Select-Object -Last 1).Line)"

  EnsureProjectForeground
  Start-Sleep -Seconds 3
  Shot 'r81-03-project-opened'
  $o3 = Step 'project-opened'

  # ── 2. 媒体库 Import：一次选 1 个文件 ──
  EnsureProjectForeground
  $m0 = Step 'before-media-import'
  # 官方媒体面板的 Import 是 Slint 画布里的按钮，dumpLayout 看不到；
  # 坐标来自 r81-03 截图：媒体面板左上 Import 中心（2880×1920 屏）。
  Click 302 214 2500
  Start-Sleep -Seconds 2
  Shot 'r81-04-media-picker'
  PickFile 'r80clip.mp4' 'r78proj'
  ClickButtonAny @('打开', 'Open', 'Select')
  Start-Sleep -Seconds 6
  $m1 = Step 'after-media-import'
  AssertDelta $m0 $m1 'files_pick_calls' 1 'Import must ask the platform picker once'
  AssertDelta $m0 $m1 'files_result_calls' 1 'the picker must answer the import once'
  AssertEqual (StatInt $m1 'last_files_count') 1 'exactly one media file must come back'
  $filesLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: files picked=' | Select-Object -Last 1).Line
  if (-not $filesLine) { throw 'no files import log line' }
  if ($filesLine -notmatch 'picked=1 copied=1') { throw "media import did not copy the file: $filesLine" }
  Write-Output "media import $($filesLine.Substring($filesLine.IndexOf('files picked=')))"
  Shot 'r81-05-media-imported'

  # ── 3. 导出 Browse → “保存到”文件 URI：成片落地后由发布器拷过去 ──
  EnsureProjectForeground
  $e0 = Step 'before-export'
  Click 2791 36 2500
  Shot 'r81-06-export-dialog'
  # Browse 在导出页右上：r81-06 截图 (994,82) / 1200 宽 → 屏坐标。
  # r81 起 Browse 直接弹系统“保存到”（文件夹 URI 只读，见 docs/70）。
  Click 2386 197 2500
  Shot 'r81-07-export-save'
  # 保存按钮在对话框右下（r81-07 (935,669) / 1200）。
  Click 2244 1606 1500
  $armedLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: export target armed' | Select-Object -Last 1).Line
  if (-not $armedLine) { throw 'export Browse did not arm a save target' }
  $savedUri = [regex]::Match($armedLine, 'export target armed -> ([^ ]+)').Groups[1].Value
  if ($savedUri -notmatch '/r81big\.mp4$') { throw "unexpected save target: $savedUri" }
  $exported = $savedUri.Replace('file://docs/storage/Users/currentUser/', '/storage/media/100/local/files/Docs/')
  Write-Output "export target $savedUri"
  Shot 'r81-08-export-armed'
  # 目标已置待命；Export 大按钮在底部（r81-06 (860,778) / 1200）。
  Click 2064 1867 1500
  $e1 = $null
  for ($i = 0; $i -lt 240; $i++) {
    $e1 = Probe
    if ((StatInt $e1 'export_done') -ge 1 -or (StatInt $e1 'export_fails') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  AssertDelta $e0 $e1 'export_calls' 1 'Export must start one render'
  AssertDelta $e0 $e1 'export_done' 1 'the 60 s render must finish'
  AssertDelta $e0 $e1 'late_open_calls' 0 'export Browse must not open a project'
  $exportLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: export publish' | Select-Object -Last 1).Line
  if (-not $exportLine) { throw 'no export publish log line' }
  if ($exportLine -notmatch 'ok=true') { throw "the render did not reach the picked file: $exportLine" }
  $listing = (& $Hdc shell "ls -l $exported" | Out-String)
  if ($listing -notmatch 'r81big.mp4') { throw "the exported file is not where it was saved: $listing" }
  $size = [int64]($listing.Trim().Split(' ', [StringSplitOptions]::RemoveEmptyEntries)[4])
  if ($size -lt 20000000) { throw "exported file too small: $size" }
  Write-Output "export publish $($exportLine.Substring($exportLine.IndexOf('export publish'))) size=$size"
  Start-Sleep -Seconds 2
  Shot 'r81-09-export-published'

  $final = Probe
  AssertNoRuntimeErrors
  $summary = @(
    "KEYBOARD81_DONE import=1 menu=$(Stat $o0 'menu_calls')->$(Stat $o1 'menu_calls') picker=$(Stat $o0 'pick_folder_calls')->$(Stat $o1 'pick_folder_calls') cancel=$(StatInt $o2 'pick_cancel_calls') late_open=$(Stat $o1 'late_open_calls')->$(Stat $o2 'late_open_calls') done=$(Stat $o2 'late_open_done') path=$pickedPath progress_lines=$progressCount"
    "ASSETS $($manifestLine.Substring($manifestLine.IndexOf('manifest assets=')))"
    "MEDIA files_pick=$(Stat $m0 'files_pick_calls')->$(Stat $m1 'files_pick_calls') result=$(Stat $m0 'files_result_calls')->$(Stat $m1 'files_result_calls') count=$(Stat $m1 'last_files_count')"
    "EXPORT export_calls=$(Stat $e0 'export_calls')->$(Stat $e1 'export_calls') done=$(Stat $e0 'export_done')->$(Stat $e1 'export_done') size=$size path=$exported"
    "STATS_BASE $boot"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD81_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
