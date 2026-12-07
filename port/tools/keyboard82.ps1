param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r82',
  [ValidateSet('hd', 'multi')][string]$Mode = 'multi',
  [int]$ExpectedAssets = 4,
  [int64]$ExpectedBytes = 0,
  [string]$ExpectedName = 'r82multi'
)

# r82：① 1080p 崩溃归因复现（Mode=hd）；② 多素材 N/M 进度与失败回退（Mode=multi）。
# 外部样本目录 Documents/r78proj 里已经放好 r82hd.mp4 与 a10/b8/c12/d6 四个 720p 片段；
# 本脚本只把对应 concat.json 推成目录里的 concat.json，再从干净数据走 Ctrl+O。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$Remote = '/storage/media/100/local/files/Docs/Documents/r78proj'
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$LogFile = Join-Path $OutDir "r82-$Mode.log"
$SummaryFile = Join-Path $OutDir "r82-$Mode-keyboard-summary.txt"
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r82layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r82layout.json "$env:TEMP\r82layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r82layout.json" -Raw | ConvertFrom-Json)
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
function ProgressLines {
  return (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: import progress' | ForEach-Object { $_.Line })
}

try {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc file send "$Local\concat-$Mode.json" "$Remote/concat.json" | Out-Null
  & $Hdc shell "ls -l $Remote/concat.json" | Out-Null
  StartApp
  $boot = Step 'boot'
  Shot "r82-$Mode-00-welcome"

  $o0 = Step 'before-ctrl-o'
  Chord 29 24 2500
  $o1 = Step 'ctrl-o-sheet'
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  if (([int64](Stat $o1 'pick_folder_calls')) - ([int64](Stat $o0 'pick_folder_calls')) -ne 1) { throw 'open must reach the picker hook' }
  Shot "r82-$Mode-01-picker-sheet"

  Click 640 800 1200
  DoubleClick 640 800 1500
  Shot "r82-$Mode-01-picker-documents"
  ClickRow 'r78proj'
  ClickButtonAny @('选择', 'Select') 200
  Shot "r82-$Mode-02-importing-a"

  # 拷贝 + 延迟打开；同时盯进程存活（1080p 崩溃在 queued 后约 0.4 s）。
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 25; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  $progress = ProgressLines
  $progress | Set-Content -LiteralPath (Join-Path $OutDir "r82-$Mode-progress.txt") -Encoding ASCII
  if ($died) {
    Shot "r82-$Mode-CRASH"
    Add-Content -LiteralPath $StepsFile -Value "process-died after import" -Encoding ASCII
    $crashDir = Join-Path $OutDir "faultlogger"
    New-Item -ItemType Directory -Force -Path $crashDir | Out-Null
    & $Hdc file recv /data/log/faultlog/faultlogger $crashDir 2>&1 | Out-Null
    Write-Output 'CRASH: app process died during import; faultlog pulled'
    foreach ($line in (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'onAbilityDied|AppRecovery|Cpp Crash|SIGSEGV' | ForEach-Object { $_.Line })) { Write-Output $line }
    return
  }
  $o2 = Step 'import-done'
  Shot "r82-$Mode-03-project-opened"
  if (([int64](Stat $o2 'pick_cancel_calls')) - ([int64](Stat $o1 'pick_cancel_calls')) -ne 1) { throw 'picker must answer empty at once' }
  if (([int64](Stat $o2 'late_open_calls')) - ([int64](Stat $o1 'late_open_calls')) -ne 1) { throw 'the copy must ask for the late open once' }
  if ((StatInt $o2 'late_open_done') -ne 1) { throw 'the late open must land on a project' }
  if ((StatInt $o2 'late_open_fails') -ne 0) { throw 'late open reported a failure' }

  $manifestLine = (& $Hdc shell 'hilog -x' | Select-String 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  if (-not $manifestLine) { throw 'no manifest import log line' }
  Write-Output "manifest: $manifestLine"
  if ($manifestLine -notmatch "assets=$ExpectedAssets copied=$ExpectedAssets") {
    throw "assets were not all copied: $manifestLine"
  }
  if ($ExpectedBytes -gt 0) {
    $bytes = [int64]([regex]::Match($manifestLine, 'bytes=(\d+)').Groups[1].Value)
    if ($bytes -ne $ExpectedBytes) { throw "copied bytes mismatch (actual=$bytes expected=$ExpectedBytes)" }
  }
  $fileIndices = @()
  foreach ($line in $progress) {
    $m = [regex]::Match($line, 'import progress (\d+)/(\d+)')
    if ($m.Success) { $fileIndices += [int]$m.Groups[1].Value }
  }
  $distinct = ($fileIndices | Sort-Object -Unique)
  Write-Output ("progress lines=" + $progress.Count + " distinct-files=" + ($distinct -join ','))
  if ($Mode -eq 'multi') {
    if ($progress.Count -lt $ExpectedAssets) { throw "expected at least $ExpectedAssets progress lines, got $($progress.Count)" }
    for ($n = 1; $n -le $ExpectedAssets; $n++) {
      if ($distinct -notcontains $n) { throw "progress never reported file $n/$ExpectedAssets" }
    }
    $lastLine = $progress | Select-Object -Last 1
    if ($lastLine -notmatch 'pct=100.0') { throw "final progress must reach 100.0: $lastLine" }
  }
  $summary = @(
    "mode: $Mode"
    "expected: name=$ExpectedName assets=$ExpectedAssets bytes=$ExpectedBytes"
    "manifest: $manifestLine"
    "progress-lines: $($progress.Count)"
    "progress-files: $($distinct -join ',')"
    "late-open: calls=$(Stat $o2 'late_open_calls') done=$(Stat $o2 'late_open_done') fails=$(Stat $o2 'late_open_fails')"
    "project-visible: see r82-$Mode-03-project-opened.png"
    'KEYBOARD82_DONE'
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  Write-Output 'KEYBOARD82_DONE'
} finally {
  Stop-Transcript | Out-Null
}
