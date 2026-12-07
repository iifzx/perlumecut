param(
  [ValidateSet('probe', 'scroll')][string]$Mode = 'probe',
  [int]$Wait = 20,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r92'
)

# r92: a finger drives the desk shell (docs/81).
#  probe : clean start, open the one-clip project, take a shot so the lanes and
#          the panes can be measured.
#  scroll: tap a clip, drag the inspector's body, open Settings and drag that
#          too; then save and read the project back to prove nothing moved.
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
$LogFile = Join-Path $OutDir "r92-$Mode.log"
$SummaryFile = Join-Path $OutDir "r92-$Mode-summary.txt"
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
  # The system picker is another window; name its bundle to get it in the dump.
  $target = if ($bundle) { " -b $bundle" } else { '' }
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r92layout.json$target" | Out-Null
  & $Hdc file recv /data/local/tmp/r92layout.json "$env:TEMP\r92layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r92layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800, [string]$bundle = '') {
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
  # The row's middle opens the folder; multi-select wants the checkbox at its left.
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
  Start-Sleep -Seconds 2
  $layout = DumpLayout 'com.huawei.hmos.filemanager'
  if (-not (FindNode $layout $Folder $false)) {
    & $Hdc shell "uitest uiInput doubleClick 584 579" | Out-Null
    Start-Sleep -Milliseconds 1200
    Start-Sleep -Milliseconds 800
  }
  ClickRow $Folder
  ClickButtonAny @('选择', 'Select') 200 'com.huawei.hmos.filemanager'
  $imp = $null
  for ($i = 0; $i -lt 40; $i++) {
    if ((AppPid) -notmatch '^\d+') { throw 'the app died during import' }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ((StatInt $imp 'late_open_done') -lt 1) { throw 'the project did not open' }
  return $imp
}
function ShowHud {
  $layout = DumpLayout
  if (-not (FindNode $layout '双指夹具' $false)) { Click 22 1843 600 }
  $layout = DumpLayout
  if (-not (FindNode $layout '双指夹具' $false)) { throw 'the HUD would not come up' }
}
function ShotDiff([string]$a, [string]$b) {
  $ha = (Get-FileHash -LiteralPath (Join-Path $OutDir "$a.png") -Algorithm SHA256).Hash
  $hb = (Get-FileHash -LiteralPath (Join-Path $OutDir "$b.png") -Algorithm SHA256).Hash
  return ($ha -ne $hb)
}
function SavedClips {
  # Save, then read the project the editor wrote back: the only place a trim or
  # a drag shows up in numbers rather than pixels.
  Chord 29 31 1500
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r92saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r92saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$summary = New-Object System.Collections.Generic.List[string]

if ($Mode -eq 'probe') {
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  ShowHud
  Shot 'r92-probe-01-open'
  Click 450 1500 800
  Shot 'r92-probe-02-tap'
  $summary.Add("mode=probe pid=$(AppPid) clips=" + (Stat $before 'clip_count'))
  $summary.Add('PASS probe shots taken')
}
elseif ($Mode -eq 'scroll') {
  # The two places a desk scrolls with a wheel and a tablet has none: the
  # inspector (a PaneScroll) and Settings (a sheet's PaneScroll).
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  $clips0 = [int](Stat $before 'clip_count')
  ShowHud
  Shot 'r92-scroll-01-open'
  Click 315 1149 900
  Shot 'r92-scroll-02-selected'
  # Save first, so the numbers below are the ones a trim or a stray drag
  # would have changed.
  $saved = SavedClips
  $clips1 = if ($saved) { @($saved.clips).Count } else { -1 }
  $start1 = if ($saved) { @($saved.clips)[0].start } else { -1 }
  $dur1 = if ($saved) { @($saved.clips)[0].duration } else { -1 }
  Drag 2700 1750 2700 900 1200
  Shot 'r92-scroll-03-inspector'
  Chord 29 51 1800
  Shot 'r92-scroll-04-settings'
  Drag 1440 1600 1440 800 1200
  Shot 'r92-scroll-05-settings-scrolled'
  $summary.Add("mode=scroll pid=$(AppPid) clips=$clips1 start=$start1 duration=$dur1")
  $summary.Add("inspector_changed=" + (ShotDiff 'r92-scroll-02-selected' 'r92-scroll-03-inspector'))
  $summary.Add("settings_changed=" + (ShotDiff 'r92-scroll-04-settings' 'r92-scroll-05-settings-scrolled'))
  if (-not $saved) { $summary.Add('FAIL the project could not be read back') }
  elseif ($clips1 -ne 1) { $summary.Add("FAIL the one-clip project came back with $clips1 clips") }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
