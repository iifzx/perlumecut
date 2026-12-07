param(
  [ValidateSet('devices', 'touch', 'pinch', 'export', 'hold')][string]$Mode = 'devices',
  [int]$Wait = 20,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r90'
)

# r90：手机壳删除、卡片与预览合并到一个 GL 设备、真多点触摸（docs/80）。
#  devices：清数据冷启动，核对只有一条开设备路径（cards 画在预览那台设备上），进程存活
#  touch  ：打开单片段工程，单击选片段 + 拖时间线，验单指路径没被 Touch 事件改坏
#  pinch  ：同一工程，HUD「双指夹具」喂两根手指，验 scale 手势真的让时间线缩放
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$LogFile = Join-Path $OutDir "r90-$Mode.log"
$SummaryFile = Join-Path $OutDir "r90-$Mode-summary.txt"
Start-Transcript -Path $LogFile -Force | Out-Null

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Drag([int]$x1, [int]$y1, [int]$x2, [int]$y2, [int]$wait = 900) {
  & $Hdc shell uitest uiInput drag $x1 $y1 $x2 $y2 800 | Out-Null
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
  Start-Sleep -Seconds 8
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
function DumpLayout([string]$bundle = '') {
  # 系统选择器是另一个窗口，合并导出时它不一定在里面；点名要它的包。
  $target = if ($bundle) { " -b $bundle" } else { '' }
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r90layout.json$target" | Out-Null
  & $Hdc file recv /data/local/tmp/r90layout.json "$env:TEMP\r90layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r90layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800, [string]$bundle = '') {
  # 系统选择器的 sheet 有入场动画：按钮会晚一帧才进无障碍树，多试几次。
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $layout = DumpLayout $bundle
    foreach ($text in $texts) {
      $attrs = FindNodeExact $layout $text
      if (-not $attrs) { $attrs = FindNode $layout $text $false }
      if ($attrs) {
        $point = BoundsCenter $attrs.bounds
        if ($point) {
          Click $point[0] $point[1] $wait
          return $text
        }
      }
    }
    Start-Sleep -Milliseconds 700
  }
  throw "none of the buttons were found: ($($texts -join ','))"
}
function ClickRow([string]$text) {
  # 行中央会进目录，多选要的是行左端的复选框：点到 bounds 左边缘 +38。
  $layout = DumpLayout 'com.huawei.hmos.filemanager'
  $attrs = FindNode $layout $text $true
  if ($attrs) {
    $m = [regex]::Match($attrs.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if ($m.Success) {
      $x = [int]$m.Groups[1].Value + 38
      $y = [int]((([int]$m.Groups[2].Value) + ([int]$m.Groups[4].Value)) / 2)
      Click $x $y 700
      return
    }
  }
  Click 550 453 700
}
function LatestLogPath {
  $list = (& $Hdc shell "ls -1t $FilesDir/app.concat.editor/logs/*.log 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $list -or $list -match 'No such file') { throw 'no app log file yet' }
  return $list
}
function LatestLogGrep([string[]]$needles) {
  $path = LatestLogPath
  $grepArgs = ($needles | ForEach-Object { "-e '$_'" }) -join ' '
  return (& $Hdc shell "grep -F $grepArgs '$path' 2>/dev/null" | Out-String)
}
function CleanStart([string]$manifest, [string]$media) {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  if ($manifest) {
    & $Hdc file send "$Local\$manifest" "$Remote/concat.json" | Out-Null
    & $Hdc file send "$Local\$media" "$Remote/$media" | Out-Null
  }
  StartApp
}
function OpenProject {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  Start-Sleep -Seconds 2
  $layout = DumpLayout 'com.huawei.hmos.filemanager'
  if (-not (FindNode $layout $Folder $false)) {
    DoubleClick 584 579 1200
    Start-Sleep -Milliseconds 800
  }
  ClickRow $Folder
  ClickButtonAny @('选择', 'Select') 200 'com.huawei.hmos.filemanager'
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 40; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  if ((StatInt $imp 'late_open_done') -lt 1) { throw 'the project did not open' }
  return $imp
}
function HudStats {
  # HUD 的统计串从 running=true 起，含 input_down/up、active_touch_id 与 zoom_calls；
  # 它是 ArkUI 的 Text，能在无障碍树里读到（hilog 那份会被心跳行挤掉）。
  try { ShowHud } catch { }
  $layout = DumpLayout
  $node = FindNode $layout 'running=true' $false
  if (-not $node) { return '' }
  return $node.text.ToString()
}
function ShowHud {
  # 左下角热区切换 HUD：只在它没在无障碍树里时点一次。
  $layout = DumpLayout
  if (-not (FindNode $layout '双指夹具' $false)) {
    Click 22 1843 600
  }
  $layout = DumpLayout
  if (-not (FindNode $layout '双指夹具' $false)) { throw 'the HUD would not come up' }
}

$summary = New-Object System.Collections.Generic.List[string]

if ($Mode -eq 'devices') {
  CleanStart '' ''
  $waitSeconds = [Math]::Max(6, $Wait)
  Start-Sleep -Seconds $waitSeconds
  $appPid = AppPid
  $cards = LatestLogGrep @('drawing ')
  $cardLines = ($cards -split "`n" | Where-Object { $_ -match 'cards\s+drawing \d+ cards on' })
  $gr = LatestLogGrep @('device opened', 'previews draw on', 'the setting to draw on the GPU is off')
  $report = (& $Hdc shell "ls -1 $FilesDir/crash 2>/dev/null" | Out-String)
  $reportLines = ($report -split "`n" | Where-Object { $_ -match '-sig\d+\.txt$' })
  $summary.Add("mode=devices pid=$appPid")
  $summary.Add("cards_lines=$($cardLines.Count)")
  foreach ($line in $cardLines) { $summary.Add("cards: " + $line.Trim()) }
  foreach ($line in ($gr -split "`n" | Where-Object { $_.Trim() })) { $summary.Add("gpu: " + $line.Trim()) }
  $summary.Add("crash_reports=" + $reportLines.Count)
  Shot 'r90-devices-01-start'
  if ($appPid -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ($cardLines.Count -eq 0) { $summary.Add('FAIL no cards were drawn') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'touch') {
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  Shot 'r90-touch-01-open'
  ShowHud
  $hud0 = HudStats
  # 时间线第一个片段：物理 (450,1775)；点中后右侧检查器会换成 Video。
  Click 450 1775 700
  $hud1 = HudStats
  Shot 'r90-touch-02-selected'
  # 单指拖：在轨道区从右往左划，播放头跟着走，手指抬起后不能留 active。
  Drag 2400 1775 1200 1775 900
  Start-Sleep -Milliseconds 600
  $hud2 = HudStats
  Shot 'r90-touch-03-dragged'
  $summary.Add("mode=touch hud=$($hud2.Length) chars")
  $summary.Add("before: " + $hud0)
  $summary.Add("after tap: " + $hud1)
  $summary.Add("after drag: " + $hud2)
  $appPid = AppPid
  $down = if ($hud2 -match 'input_down=(\d+)') { [int]$matches[1] } else { -1 }
  $up = if ($hud2 -match 'input_up=(\d+)') { [int]$matches[1] } else { -1 }
  $errors = if ($hud2 -match 'input_errors=(\d+)') { [int]$matches[1] } else { -1 }
  $active = if ($hud2 -match 'active_touch_id=(-?\d+)') { [int]$matches[1] } else { -99 }
  $dropped = if ($hud2 -match 'input_dropped_down=(\d+)') { [int]$matches[1] } else { -1 }
  if ($appPid -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ($down -lt 2 -or $up -lt 2) { $summary.Add('FAIL the fingers were not reported') }
  elseif ($errors -ne 0) { $summary.Add("FAIL input errors=$errors") }
  elseif ($active -ne -1) { $summary.Add("FAIL a finger is still down (active=$active)") }
  elseif ($dropped -ne 0) { $summary.Add("FAIL dropped downs=$dropped") }
  else { $summary.Add("PASS down=$down up=$up errors=$errors active=$active dropped=$dropped") }
}
elseif ($Mode -eq 'export') {
  # 导出也走 off_thread：设备合并后它借的是同一台设备，得真导一次（docs/80）。
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  $d0 = StatInt $before 'export_done'
  Shot 'r90-export-01-open'
  Click 2840 27 1500
  Click 2233 1882 1500
  $done = $null
  for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Seconds 1
    $done = Probe
    if ((StatInt $done 'export_done') -gt $d0) { break }
    if ((AppPid) -notmatch '^\d+') { break }
  }
  Shot 'r90-export-02-done'
  $path = Stat $done 'last_export_path'
  $summary.Add("mode=export export_done " + $d0 + " -> " + (Stat $done 'export_done') + " fails=" + (Stat $done 'export_fails'))
  $summary.Add("path=$path")
  $size = (& $Hdc shell "ls -l $path 2>/dev/null" | Out-String).Trim()
  $summary.Add("file=$size")
  $appPid = AppPid
  if ($appPid -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ((StatInt $done 'export_done') -le $d0) { $summary.Add('FAIL the export never finished') }
  elseif ((Stat $done 'export_fails') -ne '0') { $summary.Add('FAIL the export failed') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'hold') {
  # 长按 = 右键（r91）：平板上没有右键，片段菜单只能靠长按。
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  ShowHud
  Shot 'r90-hold-01-open'
  & $Hdc shell "uitest uiInput longClick 450 1775" | Out-Null
  Start-Sleep -Milliseconds 1400
  Shot 'r90-hold-02-menu'
  $touch = LatestLogGrep @('long press:')
  $lines = ($touch -split "`n" | Where-Object { $_ -match 'long press:' })
  $summary.Add("mode=hold clips=" + (Stat $before 'late_open_done'))
  foreach ($line in $lines) { $summary.Add('hold: ' + $line.Trim()) }
  $appPid = AppPid
  $fired = ($lines | Where-Object { $_ -match 'a right click at' }).Count
  if ($appPid -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ($fired -lt 1) { $summary.Add('FAIL the hold never became a right click') }
  else { $summary.Add('PASS the hold became a right click') }
}
elseif ($Mode -eq 'pinch') {
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  ShowHud
  Shot 'r90-pinch-01-open'
  $zoom0 = StatInt $before 'zoom_calls'
  $spp0 = Stat $before 'timeline_spp'
  ClickButtonAny @('双指夹具') 1400
  Start-Sleep -Milliseconds 900
  $after = Probe
  $zoom1 = StatInt $after 'zoom_calls'
  $spp1 = Stat $after 'timeline_spp'
  Shot 'r90-pinch-02-zoomed'
  $touch = LatestLogGrep @('concat-ohos input touch:', 'pinch fixture:')
  $touchLines = ($touch -split "`n" | Where-Object { $_ -match 'input (touch|pinch fixture):' })
  $summary.Add("mode=pinch zoom $zoom0 -> $zoom1 spp $spp0 -> $spp1")
  $summary.Add("touch_lines=" + $touchLines.Count)
  foreach ($line in ($touchLines | Select-Object -First 4)) { $summary.Add('touch: ' + $line.Trim()) }
  foreach ($line in ($touchLines | Select-Object -Last 2)) { $summary.Add('touch: ' + $line.Trim()) }
  $appPid = AppPid
  if ($appPid -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ($zoom1 -le $zoom0) { $summary.Add('FAIL the pinch did not zoom') }
  elseif ($spp1 -eq $spp0) { $summary.Add('FAIL the timeline scale did not change') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
