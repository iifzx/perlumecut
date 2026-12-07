param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r83',
  [ValidateSet('all', 'missing', 'gc', 'crash')][string]$Mode = 'all'
)

# r83：⑧ 应用内崩溃兜底（信号处理器落现场 + 下次启动上报）；⑨ 缺素材失败回退；
# ⑩ picked 旧副本 GC 删除分支夹具。每个场景前 bm clean -d，从欢迎页开始。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$Remote = '/storage/media/100/local/files/Docs/Documents/r78proj'
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$CrashDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/crash'
$PickedDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files/picked'
$LogFile = Join-Path $OutDir "r83-$Mode.log"
$SummaryFile = Join-Path $OutDir 'r83-keyboard-summary.txt'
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
  Start-Sleep -Seconds 10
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
  Add-Content -LiteralPath $StepsFile -Value ("$label $line") -Encoding ASCII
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r83layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r83layout.json "$env:TEMP\r83layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r83layout.json" -Raw | ConvertFrom-Json)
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
        Write-Output "clicked button $text"
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
}
# HUD 15 秒自动收起；先找按钮，找不到就点左下角热区把它叫出来。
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
  Write-Output "clicked HUD $text"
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
  if (([int64](Stat $o1 'pick_folder_calls')) - ([int64](Stat $o0 'pick_folder_calls')) -ne 1) { throw 'open must reach the picker hook' }
  Click 640 800 1200
  DoubleClick 640 800 1500
  ClickRow 'r78proj'
  ClickButtonAny @('选择', 'Select') 200
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 25; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  $o2 = Step 'import-done'
  return @{ Before = $o1; After = $o2; Import = $imp }
}
function ManifestLine {
  $line = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if (-not $line) { throw 'no manifest import log line' }
  return $line
}
function ProgressLines {
  return (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: import progress' | ForEach-Object { $_.Line })
}
function GcLines {
  return (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: picked gc' | ForEach-Object { $_.Line })
}

function RunMissing([string]$tag) {
  Write-Output "== scenario missing ($tag) =="
  CleanStart 'concat-missing.json'
  Shot "r83-$tag-00-welcome"
  $open = OpenProject
  Shot "r83-$tag-01-project-opened"
  $manifest = ManifestLine
  Write-Output "manifest: $manifest"
  if ($manifest -notmatch 'assets=4 copied=3') { throw "missing asset must fall back to 3/4: $manifest" }
  $failLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest copy failed' | Select-Object -Last 1).Line
  if (-not $failLine -or $failLine -notmatch 'missing\.mp4') { throw "no failure line for missing.mp4: $failLine" }
  $progress = ProgressLines
  $progress | Set-Content -LiteralPath (Join-Path $OutDir "r83-$tag-progress.txt") -Encoding ASCII
  if ($progress.Count -lt 3) { throw "expected at least 3 progress lines, got $($progress.Count)" }
  $summary = @(
    'scenario: missing asset fallback'
    "manifest: $manifest"
    "failed: $failLine"
    "progress-lines: $($progress.Count)"
    "late-open: calls=$(Stat $open.After 'late_open_calls') done=$(Stat $open.After 'late_open_done') fails=$(Stat $open.After 'late_open_fails')"
    'KEYBOARD83_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r83-$tag-summary.txt") -Encoding ASCII
  return $summary
}

function RunGc([string]$tag) {
  Write-Output "== scenario picked gc fixture ($tag) =="
  CleanStart 'concat-multi.json'
  Shot "r83-$tag-00-welcome"
  $open = OpenProject
  Shot "r83-$tag-01-project-opened"
  $manifest = ManifestLine
  if ($manifest -notmatch 'assets=4 copied=4') { throw "multi import must copy all 4: $manifest" }
  $listed = (& $Hdc shell "ls $PickedDir" | Out-String)
  Write-Output "picked before: $($listed.Trim())"
  ClickHudButton 'GC 夹具'
  Start-Sleep -Seconds 2
  $gcs = GcLines
  $gcs | Set-Content -LiteralPath (Join-Path $OutDir "r83-$tag-gc.txt") -Encoding ASCII
  $fixture = ($gcs | Select-String 'fixture created' | Select-Object -Last 1).Line
  $gcLine = ($gcs | Select-String 'picked gc scanned=' | Select-Object -Last 1).Line
  if (-not $fixture) { throw 'the fixture was never created' }
  if (-not $gcLine) { throw 'no picked gc summary line' }
  Write-Output "gc: $gcLine"
  if ($gcLine -notmatch 'scanned=(\d+) removed=(\d+) kept=(\d+) failed=(\d+)') { throw "gc fields unreadable: $gcLine" }
  if ([int]$Matches[2] -lt 1) { throw "the fixture must be deleted: $gcLine" }
  if ([int]$Matches[4] -ne 0) { throw "gc delete must not fail: $gcLine" }
  $after = (& $Hdc shell "ls $PickedDir" | Out-String)
  Write-Output "picked after: $($after.Trim())"
  if ($after -match 'r83fx-') { throw 'the fixture directory is still there' }
  Shot "r83-$tag-02-after-gc"
  $summary = @(
    'scenario: picked gc delete branch'
    "fixture: $fixture"
    "gc: $gcLine"
    "picked-after: $($after.Trim())"
    'KEYBOARD83_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r83-$tag-summary.txt") -Encoding ASCII
  return $summary
}

function RunCrash([string]$tag) {
  Write-Output "== scenario crash guard ($tag) =="
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "mkdir -p $CrashDir 2>/dev/null" | Out-Null
  StartApp
  $boot = ''
  for ($i = 0; $i -lt 8; $i++) {
    $boot = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: crash boot crash guard' | Select-Object -Last 1).Line
    if ($boot) { break }
    Start-Sleep -Seconds 2
  }
  if (-not $boot) { throw 'no crash boot line' }
  Write-Output "boot: $boot"
  if ($boot -notmatch 'reports=0' -or $boot -notmatch 'unclean=false') { throw "first boot must be clean: $boot" }
  Shot "r83-$tag-00-welcome"
  ClickHudButton '崩溃测试'
  Start-Sleep -Seconds 4
  if ((AppPid) -match '^\d+') { throw 'the crash test did not kill the process' }
  Write-Output 'process died after the crash test'
  $listing = (& $Hdc shell "ls -l $CrashDir" | Out-String)
  Write-Output "crash dir: $($listing.Trim())"
  if ($listing -notmatch '-sig11\.txt') { throw "no SIGSEGV report on disk: $listing" }
  $pull = Join-Path $OutDir "r83-$tag-crash"
  New-Item -ItemType Directory -Force -Path $pull | Out-Null
  & $Hdc file recv $CrashDir $pull 2>&1 | Out-Null
  $report = Get-ChildItem -LiteralPath $pull -Recurse -Filter '*-sig11.txt' | Select-Object -First 1
  if (-not $report) { throw 'the SIGSEGV report was not pulled' }
  $text = Get-Content -LiteralPath $report.FullName -Raw
  if ($text -notmatch 'signal=11') { throw 'report has no signal header' }
  if ($text -notmatch '/system/lib64') { throw 'report has no maps entries' }
  if ($text -notmatch 'log:\n') { throw 'report has no log tail' }
  Write-Output "report: $($report.Name) $($report.Length) B"
  # 二次启动：scan 应把上一会话的 lock 改名，并摘要出最新报告。
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 12
  $scan = ''
  for ($i = 0; $i -lt 12; $i++) {
    $scan = (& $Hdc shell 'hilog -x' | Select-String 'crash scan dir=' | Select-Object -Last 1).Line
    if ($scan) { break }
    Start-Sleep -Seconds 2
  }
  if (-not $scan) { throw 'no crash scan line on the second boot' }
  Write-Output "scan: $scan"
  if ($scan -notmatch 'reports=\d+') { throw "scan has no report count: $scan" }
  if ($scan -notmatch 'latest=\S*-sig11\.txt') { throw "scan did not surface the SIGSEGV report: $scan" }
  if ($scan -notmatch 'unclean=true') { throw "scan should mark the previous session unclean: $scan" }
  Shot "r83-$tag-01-restarted"
  $summary = @(
    'scenario: in-app crash guard'
    "first-boot: $boot"
    "crash-dir: $($listing.Trim())"
    "report: $($report.Name) $($report.Length) B"
    "second-boot: $scan"
    'KEYBOARD83_DONE'
  )
  $summary | Set-Content -LiteralPath (Join-Path $OutDir "r83-$tag-summary.txt") -Encoding ASCII
  return $summary
}

try {
  $all = @()
  if ($Mode -eq 'all' -or $Mode -eq 'missing') { $all += RunMissing 'missing' }
  if ($Mode -eq 'all' -or $Mode -eq 'gc') { $all += RunGc 'gc' }
  if ($Mode -eq 'all' -or $Mode -eq 'crash') { $all += RunCrash 'crash' }
  $all | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  Write-Output 'KEYBOARD83_DONE'
} finally {
  Stop-Transcript | Out-Null
}

