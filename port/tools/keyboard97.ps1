param(
  [ValidateSet('probe', 'key')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r97'
)

# r97: the lane switches (mute / visibility / lock). The first two write the
# document, so the saved concat.json is the proof; lock is view state, so the
# proof is a drag that must not move the clip.
#
#  probe  : open the two-clip fixture, photograph the timeline, save once.
#  header : mute T1, save; hide T1, save; lock T1 and drag its clip, save
#           (start must not move); unlock, drag again (start must move).
#
# Coordinates are PHYSICAL pixels (2880x1920); `uitest uiInput` takes them
# that way (docs/02 section 7). Gestures use `swipe`/`drag` so the press
# never rests long enough to become a long press (docs/02 section 7, item 2).
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r96kf'
$Manifest = 'concat.json'
$Media = 'd6a.mp4'
$LogFile = Join-Path $OutDir "r97-$Mode.log"
$SummaryFile = Join-Path $OutDir "r97-$Mode-summary.txt"
Start-Transcript -Path $LogFile -Force | Out-Null

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Swipe([int]$x1, [int]$y1, [int]$x2, [int]$y2, [int]$wait = 1200) {
  & $Hdc shell uitest uiInput swipe $x1 $y1 $x2 $y2 400 | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Drag([int]$x1, [int]$y1, [int]$x2, [int]$y2, [int]$wait = 1200) {
  # `drag` at 40000 leaves the press resting and the clip answers with its
  # long-press menu (r97-header-03 kept the menu open). `swipe` at 400 moves
  # at once, which is what a clip drag needs.
  & $Hdc shell uitest uiInput swipe $x1 $y1 $x2 $y2 400 | Out-Null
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
function ClickRow([string]$text) {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r97layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r97layout.json "$env:TEMP\r97layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r97layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
  $node = FindNode $layout $text $true
  if ($node) {
    $m = [regex]::Match($node.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if ($m.Success) {
      $x = [int]$m.Groups[1].Value + 38
      $y = [int]((([int]$m.Groups[2].Value) + ([int]$m.Groups[4].Value)) / 2)
      Click $x $y 700
      return
    }
  }
  Click 550 453 700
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
function ClickButtonAny([string[]]$texts, [int]$wait = 800, [string]$bundle = '') {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $target = if ($bundle) { " -b $bundle" } else { '' }
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r97layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r97layout.json "$env:TEMP\r97layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r97layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($text in $texts) {
      $attrs = FindNode $layout $text $false
      if ($attrs) {
        $m = [regex]::Match($attrs.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if ($m.Success) {
          Click ([int]((([int]$m.Groups[1].Value) + ([int]$m.Groups[3].Value)) / 2)) ([int]((([int]$m.Groups[2].Value) + ([int]$m.Groups[4].Value)) / 2)) $wait
          return $text
        }
      }
    }
    Start-Sleep -Milliseconds 700
  }
  throw "none of the buttons were found: ($($texts -join ','))"
}
function CleanStart {
  Wake
  & $Hdc shell 'hilog -r' | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc file send "$Local\$Manifest" "$Remote/concat.json" | Out-Null
  & $Hdc file send "$Local\$Media" "$Remote/$Media" | Out-Null
  StartApp
}
function OpenProject {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  Start-Sleep -Seconds 2
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r97layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r97layout.json "$env:TEMP\r97layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r97layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not (FindNode $layout $Folder $false)) {
    & $Hdc shell 'uitest uiInput doubleClick 584 579' | Out-Null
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
function SavedProject {
  Chord 29 31 1500
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r97saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r97saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r97saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r97saved.json" -Raw -Encoding UTF8)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

# Measured on r96-probe-open.png: the first clip card x=373..565, y=1710..1895.
$clipMidX = 450; $clipMidY = 1750

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Shot 'r97-probe-open'
  Click $clipMidX $clipMidY 900
  Shot 'r97-probe-selected'
  $saved = SavedProject
  $c4 = @($saved.clips | Sort-Object start)[0]
  $summary.Add("clips=" + @($saved.clips).Count + " keys=" + @($c4.keys).Count)
  $summary.Add("late_open_done=" + (Stat $open 'late_open_done'))
  if (@($c4.keys).Count -ne 3) { $summary.Add('FAIL the fixture keys did not survive the open') }
  else { $summary.Add('PASS') }
}

elseif ($Mode -eq 'key') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Shot 'r97-key-01-selected'
  $s0 = SavedProject
  $k0 = @(@($s0.clips | Sort-Object start)[0].keys)

  # The diamonds sit on the ruler floor at y=1361; c4's three keys land at
  # x=411, 466, 520 (0.25 / 0.5 / 0.75 of a 218 px card). Drag the last one
  # 40 px right: 40/218 = +0.183 in `at`.
  $beforeAt = $k0[2].at
  Swipe 520 1361 560 1361 1200
  Shot 'r97-key-02-dragged'
  $s1 = SavedProject
  $k1 = @(@($s1.clips | Sort-Object start)[0].keys)
  $afterAt = $k1[2].at

  # A click on a diamond opens the Keyframes pane; the drag must not have
  # opened it, and the click must not move the key.
  Click 466 1361 1200
  Shot 'r97-key-03-pane'
  $s2 = SavedProject
  $k2 = @(@($s2.clips | Sort-Object start)[0].keys)

  $summary.Add("keys=$($k0.Count) at_before=$beforeAt at_after=$afterAt click_at=$($k2[1].at)")
  if ($k0.Count -ne 3) { $summary.Add('FAIL the fixture keys are not three') }
  elseif ($afterAt -le ($beforeAt + 0.05)) { $summary.Add('FAIL the diamond drag did not move the key') }
  elseif ($afterAt -gt 1.0) { $summary.Add('FAIL the key left the clip') }
  elseif ([Math]::Abs($k2[1].at - $k1[1].at) -gt 0.002) { $summary.Add('FAIL the click on a diamond moved a key') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
