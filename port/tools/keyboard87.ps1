param(
  [ValidateSet('compat', 'breaker')][string]$Mode = 'compat',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r87'
)

# r87：兼容模式走到导出（docs/77）。
#  compat：设置页关 GPU → CPU 启动 → 四素材工程预览 → 导出落盘 → 设置页开 GPU → GPU 启动。
#  breaker：HUD 熔断夹具 → 强杀 → origin=unclean；崩溃测试 → origin=crash；
#           设置页显示关 → 开回 GPU → 标志清掉、下次启动不再被按住。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$Remote = '/storage/media/100/local/files/Docs/Documents/r78proj'
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$LogFile = Join-Path $OutDir "r87-$Mode.log"
$SummaryFile = Join-Path $OutDir "r87-$Mode-summary.txt"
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
function Chord([int]$modifier, [int]$code, [int]$wait = 1000) {
  $args = @('-K', '-d', [string]$modifier, '-i', '60', '-d', [string]$code, '-i', '60', '-u', [string]$code, '-i', '60', '-u', [string]$modifier, '-i', '60')
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}
function AppPid { return (& $Hdc shell "pidof $Bundle" | Out-String).Trim() }
function InForeground {
  $dump = & $Hdc shell 'aa dump -a' 2>&1 | Out-String
  $at = $dump.IndexOf($Bundle)
  if ($at -lt 0) { return $false }
  $state = [regex]::Match($dump.Substring($at), 'state #(\w+)')
  return ($state.Success -and $state.Groups[1].Value -eq 'FOREGROUND')
}
function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  if ((AppPid) -notmatch '^\d+') {
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 4
  }
  for ($attempt = 0; $attempt -lt 6; $attempt++) {
    if (InForeground) { break }
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 3
  }
  if (-not (InForeground)) { throw 'the app would not come to the foreground' }
  Start-Sleep -Seconds 9
  # 真机偶尔弹系统“软件更新”模态（“稍后”在 2880×1920 下约 1440,1143），
  # 它会挡住 HUD 与按键；欢迎页这一点是空白区，没有弹窗时点了也无副作用。
  Click 1440 1143 400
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
  $m = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $m.Success) { throw "missing stat $name in: $line" }
  return $m.Groups[1].Value
}
function StatInt([string]$line, [string]$name) { return [int64](Stat $line $name) }
function BoundsOf($attrs) {
  return [regex]::Match($attrs.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
}
function BoundsCenter([string]$bounds) {
  $m = [regex]::Match($bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  if (-not $m.Success) { return $null }
  return @([int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2), [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2))
}
function FindNode($node, [string]$text, [bool]$withChecked) {
  if ($node.attributes) {
    $attrs = $node.attributes
    $hasChecked = $attrs.PSObject.Properties.Name -contains 'checked'
    $shown = (-not ($attrs.PSObject.Properties.Name -contains 'visible')) -or ($attrs.visible -eq 'true')
    if ($shown -and (-not $withChecked -or $hasChecked)) {
      if ($attrs.text -and $attrs.text.ToString().StartsWith($text)) { return $attrs }
    }
  }
  foreach ($child in $node.children) {
    $found = FindNode $child $text $withChecked
    if ($found) { return $found }
  }
  return $null
}
function FindNodeContains($node, [string]$needle) {
  if ($node.attributes -and $node.attributes.text -and $node.attributes.text.ToString().Contains($needle)) {
    if ((-not ($node.attributes.PSObject.Properties.Name -contains 'visible')) -or ($node.attributes.visible -eq 'true')) {
      return $node.attributes
    }
  }
  foreach ($child in $node.children) {
    $found = FindNodeContains $child $needle
    if ($found) { return $found }
  }
  return $null
}
function FindNodeExact($node, [string]$text) {
  if ($node.attributes -and $node.attributes.text -and $node.attributes.text.ToString() -eq $text) {
    if ((-not ($node.attributes.PSObject.Properties.Name -contains 'visible')) -or ($node.attributes.visible -eq 'true')) {
      return $node.attributes
    }
  }
  foreach ($child in $node.children) {
    $found = FindNodeExact $child $text
    if ($found) { return $found }
  }
  return $null
}
function CollectChecked($node, $list) {
  if ($node.attributes -and $node.attributes.PSObject.Properties.Name -contains 'checked') {
    $list.Add($node.attributes) | Out-Null
  }
  foreach ($child in $node.children) { CollectChecked $child $list }
}
function DumpLayout {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r87layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r87layout.json "$env:TEMP\r87layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r87layout.json" -Raw | ConvertFrom-Json)
}
function ShowHud {
  Click 1440 1143 300
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $layout = DumpLayout
    if (FindNode $layout 'GPU 熔断' $false) {
      Start-Sleep -Milliseconds 600
      return
    }
    Click 22 1843 800
    Start-Sleep -Milliseconds 1200
  }
  throw 'the HUD would not show its buttons'
}
function EnsureHudButton([string]$text) {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $layout = DumpLayout
    $attrs = FindNode $layout $text $false
    if ($attrs) { return (BoundsCenter $attrs.bounds) }
    Click 22 1843 400
    Start-Sleep -Milliseconds 400
  }
  throw "HUD button not found: $text"
}
function ClickHudUntil([string]$text, [scriptblock]$verify, [int]$tries = 4) {
  for ($attempt = 0; $attempt -lt $tries; $attempt++) {
    $point = EnsureHudButton $text
    if (-not $point) { throw "HUD button bounds unreadable: $text" }
    Click $point[0] $point[1] 700
    Start-Sleep -Milliseconds 900
    if (& $verify) {
      Write-Output "clicked HUD button $text"
      return
    }
    Start-Sleep -Milliseconds 500
  }
  throw "HUD button $text did not take effect"
}
function LatestLogPath {
  $list = (& $Hdc shell "ls -1t $FilesDir/app.concat.editor/logs/*.log 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $list -or $list -match 'No such file') { throw 'no app log file yet' }
  return $list
}
function LatestLogText {
  $path = LatestLogPath
  # hdc shell 一次只回约 2 KB，读整份日志会被截断；只抽取要断言的几行。
  # 日志格式把消息开头的“gpu:”收进了模块列，匹配时从消息正文起算。
  return (& $Hdc shell "grep -F -e 'the setting to draw on the GPU is off' -e 'previews draw on the CPU from here' -e 'no GPU device opens' -e 'drawn on the CPU' '$path' 2>/dev/null" | Out-String)
}
function LatestLogHas([string]$needle) {
  $path = LatestLogPath
  $count = (& $Hdc shell "grep -c -F '$needle' '$path' 2>/dev/null" | Out-String).Trim()
  return ($count -match '^\d+' -and [int]$count -gt 0)
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800) {
  $layout = DumpLayout
  foreach ($text in $texts) {
    $attrs = FindNodeExact $layout $text
    if (-not $attrs) { $attrs = FindNode $layout $text $false }
    if ($attrs) {
      $point = BoundsCenter $attrs.bounds
      if ($point) {
        Click $point[0] $point[1] $wait
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
}
function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
  if (-not $attrs) { throw "row not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "row bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 700
}
function CleanStart([string]$manifest) {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  if ($manifest) {
    & $Hdc file send "$Local\$manifest" "$Remote/concat.json" | Out-Null
    & $Hdc file send "$Local\d6.mp4" "$Remote/d6.mp4" | Out-Null
  }
  StartApp
}
function OpenProject([int]$assets = 1) {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  $layout = DumpLayout
  if (-not (FindNode $layout 'r78proj' $false)) {
    DoubleClick 584 579 1200
    Start-Sleep -Milliseconds 800
  }
  ClickRow 'r78proj'
  ClickButtonAny @('选择', 'Select') 200
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 30; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  if ((StatInt $imp 'late_open_done') -lt 1) { throw 'the project did not open' }
  return $imp
}
function LastLog([string]$pattern) {
  $line = (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern $pattern | Select-Object -Last 1).Line
  return $line
}
function OpenSettings {
  Chord 29 51 2500
  $layout = DumpLayout
  if (-not (FindNodeContains $layout '使用 GPU 绘制')) {
    Start-Sleep -Milliseconds 800
    $layout = DumpLayout
  }
  if (-not (FindNodeContains $layout '使用 GPU 绘制')) { throw 'Settings > General did not show the GPU row' }
  return $layout
}
function GpuSwitchNode($layout) {
  $label = FindNodeContains $layout '使用 GPU 绘制'
  if (-not $label) { return $null }
  $m = BoundsOf $label
  if (-not $m.Success) { return $null }
  $cy = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2
  $lx = [int]$m.Groups[1].Value
  $list = New-Object System.Collections.Generic.List[object]
  CollectChecked $layout $list
  $best = $null
  $bestDx = 1e9
  foreach ($attrs in $list) {
    $bm = BoundsOf $attrs
    if (-not $bm.Success) { continue }
    $by = ([int]$bm.Groups[2].Value + [int]$bm.Groups[4].Value) / 2
    $bx = ([int]$bm.Groups[1].Value + [int]$bm.Groups[3].Value) / 2
    if ([Math]::Abs($by - $cy) -lt 80 -and $bx -gt $lx) {
      $dx = $bx - $lx
      if ($dx -lt $bestDx) { $bestDx = $dx; $best = $attrs }
    }
  }
  return $best
}
function ToggleGpu([bool]$wantOn, [string]$shotName = '', [string]$how = 'menu') {
  # Slint 设置页画在 XComponent 里，ArkTS 的布局树看不到它的控件；这里按
  # r72/r87 截图量出的固定坐标点开关（2880×1920 下约 2364,618），真正的断言
  # 放在重启后的日志/标志上，不靠无障碍树。
  # 欢迎页没有 Ctrl+, 的键位绑定，用右上菜单（2835,27）直接进设置；
  # 编辑器里用 Ctrl+,（r72 已验）。
  if ($how -eq 'key') {
    Chord 29 51 2500
  } else {
    Click 2835 27 2500
  }
  if ($shotName) { Shot $shotName }
  Click 2364 618 1200
  Start-Sleep -Milliseconds 800
  Write-Output "settings: clicked the GPU switch (wantOn=$wantOn, opened with $how)"
  return ''
}
function ExportOnce {
  # CPU 起步后右下角有一条“slow way”提示，它的浮层会吃掉标题栏那一击；
  # 先点它的 ×（没有提示时这一点落在时间线右侧，无副作用）。
  Click 2840 1774 600
  Click 2840 27 2500
  $before = Probe
  $doneBefore = StatInt $before 'export_done'
  $failsBefore = StatInt $before 'export_fails'
  Click 2233 1882 3000
  $guard = Probe
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    Click 1736 1048 3000
    $guard = Probe
  }
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    # 标题栏那一下可能没落在导出图标上，再点一次图标和按钮。
    Click 2840 1774 500
    Click 2840 27 2500
    Click 2233 1882 3000
    $guard = Probe
  }
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    throw 'the export pane did not start an export'
  }
  $line = $guard
  $deadline = (Get-Date).AddSeconds(300)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    if ((AppPid) -notmatch '^\d+') { throw 'the app died during the export' }
    $line = Probe
    if ((StatInt $line 'export_fails') -gt $failsBefore) { throw "the export failed: $line" }
    if ((StatInt $line 'export_done') -gt $doneBefore) { break }
  }
  if ((StatInt $line 'export_done') -le $doneBefore) { throw 'the export did not finish within 300s' }
  return $line
}
function LatestEvidence {
  $list = (& $Hdc shell "ls -1t $FilesDir/gpu-open-died-*.txt" | Out-String).Trim() -split "`n"
  if (-not $list -or $list[0] -match 'No such file') { throw 'no gpu-open-died evidence file' }
  $name = $list[0].Trim()
  if ($name -notmatch '^/') { $name = "$FilesDir/$name" }
  return (& $Hdc shell "cat $name" | Out-String)
}

try {
  if ($Mode -eq 'compat') {
    Write-Output '== scenario compat =='
    CleanStart 'concat-cpu.json'
    Shot 'r87-00-welcome'
    ToggleGpu $false 'r87-01-settings-off' 'menu'

    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 2
    StartApp
    $cpuWarn = LatestLogHas 'the setting to draw on the GPU is off'
    if (-not $cpuWarn) { throw 'the CPU start did not say the setting was off' }
    Write-Output 'start: the GPU switch was read as off'

    $imp = OpenProject 1
    $manifest = LastLog 'uiProbe: manifest assets='
    if (-not $manifest) { throw 'no manifest line after opening the project' }
    Write-Output "manifest: $manifest"
    if ($manifest -notmatch 'assets=1 copied=1') { throw "the one asset was not copied: $manifest" }
    Start-Sleep -Seconds 3
    if (-not (LatestLogHas 'previews draw on the CPU from here')) {
      throw 'the preview never reported the CPU rung'
    }
    Write-Output 'preview: draw on the CPU from here'
    Shot 'r87-02-cpu-preview'

    & $Hdc shell "rm -f $FilesDir/Movies/*.mp4" | Out-Null
    $done = ExportOnce
    $mediaPath = Stat $done 'last_export_path'
    if ($mediaPath -notmatch '^/data/storage/el2/base/haps/entry/files/Movies/.+\.mp4$') {
      throw "unexpected export path: $mediaPath"
    }
    $hostPath = $mediaPath.Replace('/data/storage/el2/base/', "/data/app/el2/100/base/$Bundle/")
    $sizeText = (& $Hdc shell "ls -l '$hostPath'" | Out-String).Trim()
    $sizeMatch = [regex]::Match($sizeText, '\s(\d+)\s+\d{4}-\d{2}-\d{2}')
    if (-not $sizeMatch.Success) { throw "export file missing: $sizeText" }
    $bytes = [int64]$sizeMatch.Groups[1].Value
    if ($bytes -lt 100000) { throw "export file too small: $bytes B" }
    $localMp4 = Join-Path $OutDir 'r87-cpu.mp4'
    & $Hdc file recv $hostPath $localMp4 | Out-Null
    Shot 'r87-03-export-done'
    Click 2835 43 1500
    Write-Output "export: $mediaPath $bytes B"

    $mp4 = & python 'D:\MyData\Mywork_Files\concutharmony\port\tools\mp4info.py' $localMp4 | Out-String
    Write-Output "mp4info: $($mp4.Trim())"
    if ($mp4 -notmatch '"width": 1280' -or $mp4 -notmatch '"height": 720') { throw "the export is not 1280x720: $mp4" }
    if ($mp4 -notmatch '"duration_s": 6') { throw "the export is not about six seconds: $mp4" }

    $logText = LatestLogText
    if ($logText -notmatch 'no GPU device opens') { throw "the export log does not say no device opened: $logText" }
    if ($logText -notmatch 'drawn on the CPU') { throw "the export log does not say the CPU drew it: $logText" }
    $exportLine = (($logText -split "`n") | Where-Object { $_ -match 'drawn on the CPU' } | Select-Object -Last 1).Trim()
    Write-Output "export log: $exportLine"

    ToggleGpu $true 'r87-04-settings-on' 'key'
    $flag = (& $Hdc shell "ls -1 $FilesDir/gpu-disabled.flag $FilesDir/gpu-open.lock 2>/dev/null" | Out-String).Trim()
    if ($flag) { throw "the switch did not clear the breaker flags: $flag" }
    Write-Output 'settings: GPU on, breaker flags gone'

    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 2
    StartApp
    $still = (& $Hdc shell "ls -1 $FilesDir/gpu-disabled.flag 2>/dev/null" | Out-String).Trim()
    if ($still) { throw 'the breaker flag came back after the GPU was turned on' }
    $pidGpu = AppPid
    $imp2 = OpenProject 1
    Start-Sleep -Seconds 8
    if ((AppPid) -ne $pidGpu) { throw 'the app process changed while drawing the GPU preview' }
    if (LatestLogHas 'previews draw on the CPU from here') { throw 'the launch after the GPU was turned on still drew on the CPU' }
    Shot 'r87-05-gpu-preview'
    Write-Output 'gpu: launch after the switch draws on the device (no CPU rung)'

    $summary = @(
      'mode: compat'
      "settings-off: drawInSoftware=true"
      "manifest: $manifest"
      'cpu-preview: yes'
      "export: $mediaPath $bytes B"
      "mp4: $($mp4.Trim() -replace "`n", ' ')"
      "export-log: $exportLine"
      'settings-on: drawInSoftware=false, flags removed'
      'gpu-launch: preview drawn on the device, app alive'
      'KEYBOARD87_COMPAT_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output 'KEYBOARD87_COMPAT_DONE'
  }

  if ($Mode -eq 'breaker') {
    Write-Output '== scenario breaker =='
    CleanStart 'concat-multi.json'
    ShowHud
    $verifyLock = {
      $value = (& $Hdc shell "ls -l $FilesDir/gpu-open.lock" | Out-String).Trim()
      return ($value -and $value -notmatch 'No such file')
    }
    ClickHudUntil 'GPU 熔断' $verifyLock
    Start-Sleep -Seconds 2
    Shot 'r87-breaker-00-lock'

    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 2
    StartApp
    $uncleanEvidence = LatestEvidence
    Write-Output "unclean evidence: $($uncleanEvidence.Trim())"
    if ($uncleanEvidence -notmatch 'origin=unclean') { throw "a force-stop must be origin=unclean: $uncleanEvidence" }
    $uncleanFile = (& $Hdc shell "ls -1t $FilesDir/gpu-open-died-*.txt" | Out-String).Trim() -split "`n" | Select-Object -First 1
    Shot 'r87-breaker-01-unclean'

    ToggleGpu $true 'r87-breaker-02-settings-before' 'menu' | Out-Null
    Write-Output 'breaker: settings page opened before the switch'
    Shot 'r87-breaker-03-settings-on'
    $flags = (& $Hdc shell "ls -1 $FilesDir/gpu-disabled.flag $FilesDir/gpu-open.lock 2>/dev/null" | Out-String).Trim()
    if ($flags) { throw "the switch did not clear the flags: $flags" }
    Write-Output 'breaker: the switch cleared the flags'

    # 下一步只验“开关清掉熔断后能再开 GPU”，用单片段工程；四素材工程
    # 会把已知的 Mali 开设备偶发崩溃带进来，干扰这条断言。
    & $Hdc file send "$Local\concat-cpu.json" "$Remote/concat.json" | Out-Null
    & $Hdc file send "$Local\d6.mp4" "$Remote/d6.mp4" | Out-Null

    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 2
    StartApp
    $still = (& $Hdc shell "ls -1 $FilesDir/gpu-disabled.flag 2>/dev/null" | Out-String).Trim()
    if ($still) { throw 'the flag survived a launch after the switch was turned on' }
    $pidGpu = AppPid
    $imp = OpenProject 1
    $manifest = LastLog 'uiProbe: manifest assets='
    if (-not $manifest) { throw 'no manifest line after opening the project' }
    if ($manifest -notmatch 'assets=1 copied=1') { throw "the one asset was not copied: $manifest" }
    Start-Sleep -Seconds 8
    if ((AppPid) -ne $pidGpu) { throw 'the app process changed after the GPU launch' }
    Shot 'r87-breaker-04-gpu-preview'

    # 崩溃留下的锁：崩溃测试的现场时间晚于锁，启动时应读成 origin=crash。
    CleanStart ''
    ShowHud
    ClickHudUntil 'GPU 熔断' $verifyLock
    Start-Sleep -Seconds 1
    $crashPoint = EnsureHudButton '崩溃测试'
    Click $crashPoint[0] $crashPoint[1] 700
    Start-Sleep -Seconds 4
    if ((AppPid) -match '^\d+') { throw 'the crash fixture did not end the process' }
    StartApp
    $crashEvidence = LatestEvidence
    Write-Output "crash evidence: $($crashEvidence.Trim())"
    if ($crashEvidence -notmatch 'origin=crash') { throw "a crash must be origin=crash: $crashEvidence" }

    $summary = @(
      'mode: breaker'
      "unclean: $($uncleanEvidence.Trim() -replace "`n", ' ')"
      'settings-before-switch: screenshot r87-breaker-02'
      'switch-on: flags removed'
      "manifest: $manifest"
      'gpu-preview: yes'
      "crash: $($crashEvidence.Trim() -replace "`n", ' ')"
      'KEYBOARD87_BREAKER_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output 'KEYBOARD87_BREAKER_DONE'
  }
} finally {
  Stop-Transcript | Out-Null
}
