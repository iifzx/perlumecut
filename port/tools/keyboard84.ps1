param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r84',
  [ValidateSet('all', 'crash', 'quota', 'relink')][string]$Mode = 'all'
)

# r84：① 崩溃报告摘要化（maps 模块表）+ 完整 maps 开关；② picked 总量配额；
# ③ 官方重链往返（缺素材 → Locate → 选替换文件 → 恢复）。
# 三场景都从干净数据起步，互不污染；逐条断言写进 outdir 的 summary。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$Remote = '/storage/media/100/local/files/Docs/Documents/r78proj'
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$CrashDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/crash'
$PickedDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/picked'
$SavedProject = "$PickedDir/r78proj/concat.json"
$LogFile = Join-Path $OutDir "r84-$Mode.log"
$StepsFile = Join-Path $OutDir "steps-$Mode.txt"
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
  $at = $dump.IndexOf('com.concutharmony.editor')
  if ($at -lt 0) { return $false }
  $state = [regex]::Match($dump.Substring($at), 'state #(\w+)')
  return ($state.Success -and $state.Groups[1].Value -eq 'FOREGROUND')
}
function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  if ((AppPid) -notmatch '^\d+') {
    & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
    Start-Sleep -Seconds 4
  }
  for ($attempt = 0; $attempt -lt 6; $attempt++) {
    if (InForeground) { break }
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 3
  }
  if (-not (InForeground)) { throw 'the app would not come to the foreground' }
  Start-Sleep -Seconds 9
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
function Step([string]$label) {
  $line = Probe
  Add-Content -LiteralPath $StepsFile -Value ("$label $line") -Encoding utf8
  return $line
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
    if (-not $withChecked -or $hasChecked) {
      if ($attrs.text -and $attrs.text.ToString().StartsWith($text)) { return $attrs }
    }
  }
  foreach ($child in $node.children) {
    $found = FindNode $child $text $withChecked
    if ($found) { return $found }
  }
  return $null
}
function DumpLayout {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r84layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r84layout.json "$env:TEMP\r84layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r84layout.json" -Raw | ConvertFrom-Json)
}
function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
  if (-not $attrs) { throw "row not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "row bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 700
  Write-Output "clicked row $text"
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800) {
  $layout = DumpLayout
  foreach ($text in $texts) {
    $attrs = FindNode $layout $text $false
    if ($attrs) {
      $point = BoundsCenter $attrs.bounds
      if ($point) {
        Click $point[0] $point[1] $wait
        Write-Output 'clicked picker button'
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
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
function ClickHudButton([string]$text) {
  $point = EnsureHudButton $text
  if (-not $point) { throw "HUD button bounds unreadable: $text" }
  Click $point[0] $point[1] 400
  Write-Output 'clicked HUD button'
}
function CleanStart([string]$manifest) {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc file send "$Local\$manifest" "$Remote/concat.json" | Out-Null
  & $Hdc shell "ls -l $Remote/concat.json" | Out-Null
  StartApp
}
function OpenProject {
  $o0 = Step 'before-ctrl-o'
  Chord 29 24 2500
  $o1 = Step 'ctrl-o-sheet'
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  Click 640 800 1200
  DoubleClick 640 800 1500
  ClickRow 'r78proj'
  ClickButtonAny @('选择', 'Select') 200
  $died = $false
  for ($i = 0; $i -lt 30; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  return (Step 'import-done')
}
function ManifestLine {
  $line = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if (-not $line) { throw 'no manifest import log line' }
  return $line
}

function LatestCrashFile {
  $listing = (& $Hdc shell "ls -1t $CrashDir" | Out-String) -split "`n"
  $name = ($listing | Where-Object { $_ -match '\-sig(11|6|7|4|8)\.txt' } | Select-Object -First 1).Trim()
  if (-not $name) { throw 'no crash report was written' }
  return $name
}

function RunCrash([string]$tag) {
  Write-Output "== scenario crash summary ($tag) =="
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
  Start-Sleep -Seconds 9
  $boot = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: crash boot crash guard' | Select-Object -Last 1).Line
  if (-not $boot) { throw 'no crash boot line' }
  if ($boot -notmatch 'maps=summary') { throw "full maps must default off: $boot" }
  Write-Output "boot: $boot"
  ClickHudButton '崩溃测试'
  Start-Sleep -Seconds 4
  if ((AppPid) -match '^\d+') { throw 'the crash test did not kill the process' }
  $name = LatestCrashFile
  $local = Join-Path $OutDir "r84-$tag-crash.txt"
  & $Hdc file recv "$CrashDir/$name" $local | Out-Null
  $text = Get-Content -LiteralPath $local -Raw
  $bytes = $text.Length
  $moduleCount = (($text -split "`n") | Where-Object { $_ -match '^module ' }).Count
  Write-Output "report: $name bytes=$bytes modules=$moduleCount"
  # r83 参照 589,393 B；摘要化后应显著变小，同时模块表仍能落到 Mali。
  if ($bytes -ge 150000) { throw "crash report is not summarized: $bytes bytes" }
  if ($moduleCount -lt 100) { throw "module table is too small: $moduleCount modules" }
  if ($text -notmatch 'maps-summary modules=\d+') { throw 'no maps-summary header' }
  if ($text -notmatch 'libmaleoon_v200\.so') { throw 'Mali module missing from the table' }
  if ($text -notmatch 'log: ') { throw 'the log tail is missing' }
  Shot "r84-$tag-01-after-crash"
  $scan = $null
  & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
  Start-Sleep -Seconds 9
  $scan = (& $Hdc shell 'hilog -x' | Select-String 'crash scan dir=' | Select-Object -Last 1).Line
  if (-not $scan) { throw 'no crash scan line on the second start' }
  Write-Output "scan: $scan"
  if ($scan -notmatch 'maps_lines=0') { throw 'the report must no longer carry raw maps lines' }
  if ($scan -notmatch 'modules=(\d+)') { throw 'scan must count module lines' }
  if ([int]$Matches[1] -lt 100) { throw "scan module count too small: $scan" }
  if ($scan -notmatch 'mali=\[module start=0x[0-9a-f]+ end=0x[0-9a-f]+ .*libmaleoon') { throw "scan must resolve the Mali module: $scan" }
  Shot "r84-$tag-02-second-start"
  $summary = @(
    'scenario: crash report summary'
    "boot: $boot"
    "report: $name bytes=$bytes modules=$moduleCount"
    "scan: $scan"
    'KEYBOARD84_CRASH_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r84-$tag-summary.txt") -Encoding utf8
  return $summary
}

function RunQuota([string]$tag) {
  Write-Output "== scenario picked quota ($tag) =="
  CleanStart 'concat-multi.json'
  Shot "r84-$tag-00-welcome"
  $o = OpenProject
  $manifest = ManifestLine
  Write-Output "manifest: $manifest"
  if ($manifest -notmatch 'assets=4 copied=4') { throw "multi import must copy all 4: $manifest" }
  Shot "r84-$tag-01-project-opened"
  ClickHudButton '配额夹具'
  Start-Sleep -Seconds 4
  $gcLine = (& $Hdc shell "hilog -x" | Select-String 'uiProbe: picked gc scanned=' | Select-Object -Last 1).Line
  if (-not $gcLine) { throw 'no picked gc summary line' }
  Write-Output "gc: $gcLine"
  if ($gcLine -notmatch 'scanned=5 removed=2 kept=3 failed=0 freed=2097152 legacy=0 quota=(\d+) total_before=(\d+) evicted=2 total_after=(\d+)') {
    throw "quota gc fields unexpected: $gcLine"
  }
  $quota = [int64]$Matches[1]
  $totalBefore = [int64]$Matches[2]
  $totalAfter = [int64]$Matches[3]
  if ($quota -ge $totalBefore) { throw 'the fixture quota must be below the current total' }
  if ($totalAfter -gt $quota) { throw "the quota pass left more than the limit: $gcLine" }
  if ($totalBefore - $totalAfter -ne 2097152) { throw "the two oldest 1 MiB dirs were not evicted: $gcLine" }
  $after = (& $Hdc shell "ls -1 $PickedDir" | Out-String)
  Write-Output "picked after: $($after.Trim())"
  if ($after -match 'r84qa-') { throw 'the oldest fixture is still there' }
  if ($after -match 'r84qb-') { throw 'the second oldest fixture is still there' }
  if ($after -notmatch 'r84qc-') { throw 'the third fixture must survive' }
  if ($after -notmatch 'r84qd-') { throw 'the fourth fixture must survive' }
  if ($after -notmatch 'r78proj') { throw 'the referenced project copy was evicted' }
  Shot "r84-$tag-02-after-quota"
  $summary = @(
    'scenario: picked quota'
    "manifest: $manifest"
    "gc: $gcLine"
    "picked-after: $($after.Trim())"
    'KEYBOARD84_QUOTA_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r84-$tag-summary.txt") -Encoding utf8
  return $summary
}

function RunRelink([string]$tag) {
  Write-Output "== scenario official relink ($tag) =="
  CleanStart 'concat-missing.json'
  Shot "r84-$tag-00-welcome"
  $o = OpenProject
  $manifest = ManifestLine
  Write-Output "manifest: $manifest"
  if ($manifest -notmatch 'assets=4 copied=3') { throw "missing asset must fall back to 3/4: $manifest" }
  $failLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest copy failed' | Select-Object -Last 1).Line
  if (-not $failLine -or $failLine -notmatch 'missing\.mp4') { throw "no failure line for missing.mp4: $failLine" }
  Start-Sleep -Seconds 2
  Shot "r84-$tag-01-relink-dialog"
  # Slint 对话框不进 ArkUI 树：Locate… 用真机截图量到的固定坐标（2880x1920）。
  Click 1774 991 2500
  $layout = DumpLayout
  if (-not (FindNode $layout '打开' $false)) { throw 'the file picker did not open from Locate' }
  # 多选列表的复选框在行左端，点行左 24 px，避免点进预览。
  $row = FindNode $layout 'd6.mp4' $true
  if (-not $row) { $row = FindNode $layout 'd6.mp4' $false }
  if (-not $row) { throw 'd6.mp4 row not found in the picker' }
  $m = [regex]::Match($row.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  if (-not $m.Success) { throw "d6 row bounds unreadable: $($row.bounds)" }
  $x = [int]$m.Groups[1].Value + 24
  $y = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
  Click $x $y 800
  ClickButtonAny @('打开') 1500
  Start-Sleep -Seconds 3
  $filesLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: files picked=' | Select-Object -Last 1).Line
  if (-not $filesLine -or $filesLine -notmatch 'picked=1 copied=1') { throw "the replacement file was not copied: $filesLine" }
  Write-Output "files: $filesLine"
  $saved = (& $Hdc shell "cat $SavedProject" | Out-String)
  if ($saved -notmatch '"path":\s*"[^"]*/files/imported/[^"]*d6\.mp4"') { throw 'the saved project does not point at the imported replacement' }
  Shot "r84-$tag-02-relinked"
  # 立即刷新时缩略图还是旧的（官方 art 缓存按 media 缓存，重开工程才重取）；
  # 这里 Ctrl+W 再点最近工程，验证恢复后的工程可重新打开且 d6 有画面。
  Chord 29 17 2000
  Click 763 400 3500
  Shot "r84-$tag-03-reopened"
  $summary = @(
    'scenario: official relink round-trip'
    "manifest: $manifest"
    "fail: $failLine"
    "files: $filesLine"
    'saved-m4: /files/imported/.../d6.mp4'
    'reopen: r84-' + $tag + '-03-reopened.png'
    'KEYBOARD84_RELINK_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r84-$tag-summary.txt") -Encoding utf8
  return $summary
}

try {
  $all = @()
  if ($Mode -eq 'all' -or $Mode -eq 'crash') { $all += RunCrash 'crash' }
  if ($Mode -eq 'all' -or $Mode -eq 'quota') { $all += RunQuota 'quota' }
  if ($Mode -eq 'all' -or $Mode -eq 'relink') { $all += RunRelink 'relink' }
  $all += 'KEYBOARD84_DONE'
  $all | Set-Content -LiteralPath (Join-Path $OutDir "r84-$Mode-keyboard-summary.txt") -Encoding utf8
  $all | Write-Output
} finally {
  Stop-Transcript | Out-Null
}

