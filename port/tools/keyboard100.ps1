param(
  [ValidateSet('probe', 'transform', 'probe2', 'adjust', 'adjust2', 'blend', 'blend2', 'blend3', 'blend4', 'speed', 'speed2', 'speed3')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r100'
)

# r100: the lane switches (mute / visibility / lock). The first two write the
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
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r95au'
$Manifest = 'concat.json'
$Media = 'd6a.mp4'
$LogFile = Join-Path $OutDir "r100-$Mode.log"
$SummaryFile = Join-Path $OutDir "r100-$Mode-summary.txt"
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
  # long-press menu (r100-header-03 kept the menu open). `swipe` at 400 moves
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r100layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r100layout.json "$env:TEMP\r100layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r100layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r100layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r100layout.json "$env:TEMP\r100layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r100layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r100layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r100layout.json "$env:TEMP\r100layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r100layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r100saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r100saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r100saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r100saved.json" -Raw -Encoding UTF8)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

$clipMidX = 450; $clipMidY = 1750

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Shot 'r100-probe-clip'
  $saved = SavedProject
  $c = @($saved.clips | Sort-Object start)[0]
  $summary.Add("c4 scale=$($c.scale) offsetX=$($c.offsetX) opacity=$($c.opacity) speed=$($c.speed) rotation=$($c.rotation)")
  $summary.Add('late_open_done=' + (Stat $open 'late_open_done'))
}

elseif ($Mode -eq 'transform') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  $s0 = SavedProject
  $c0 = @($s0.clips | Sort-Object start)[0]
  # Inspector geometry from r100-probe-clip.png: Basic tab (2327,203),
  # value fields at x≈2630, Scale y=343, Position X 401, Position Y 461,
  # Rotation 521.
  Click 2327 203 700
  Swipe 2630 343 2700 343 900
  Shot 'r100-transform-01-scale'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  Swipe 2630 401 2680 401 900
  Shot 'r100-transform-02-x'
  $s2 = SavedProject
  $c2 = @($s2.clips | Sort-Object start)[0]
  Swipe 2630 521 2680 521 900
  Shot 'r100-transform-03-rot'
  $s3 = SavedProject
  $c3 = @($s3.clips | Sort-Object start)[0]
  $summary.Add("scale $($c0.scale)->$($c1.scale) offsetX $($c0.offsetX)->$($c2.offsetX) rotation $($c0.rotation)->$($c3.rotation)")
  if ($c1.scale -le ($c0.scale + 0.05)) { $summary.Add('FAIL the scale scrub did not take') }
  elseif ([Math]::Abs($c2.offsetX) -lt 0.005) { $summary.Add('FAIL the position X scrub did not take') }
  elseif ([Math]::Abs($c3.rotation) -lt 1.0) { $summary.Add('FAIL the rotation scrub did not take') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

elseif ($Mode -eq 'probe2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # Scroll the inspector down: the pane is a PaneScroll over 2500..2870.
  Swipe 2500 1200 2500 700 900
  Shot 'r100-probe2-basic-mid'
  Swipe 2500 1200 2500 700 900
  Shot 'r100-probe2-basic-bottom'
  Click 2653 203 900
  Shot 'r100-probe2-adjust'
}

elseif ($Mode -eq 'adjust') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # Adjust tab, then scrub four fields: Exposure y=391, Saturation 328,
  # Sharpen 641, Vignette 713, all at x=2630 (r100-probe2-adjust.png).
  Click 2653 203 900
  Swipe 2630 391 2680 391 700
  Swipe 2630 328 2680 328 700
  Swipe 2630 641 2680 641 700
  Swipe 2630 713 2680 713 700
  Shot 'r100-adjust-01-scrubbed'
  $null = SavedProject
  $text = (Get-Content -LiteralPath "$env:TEMP\r100saved.json" -Raw -Encoding UTF8)
  $summary.Add('saved keys mentioning exposure/saturation:')
  foreach ($m in [regex]::Matches($text, '"[a-zA-Z]*(exposure|saturation|sharpen|vignette)[a-zA-Z]*"\s*:\s*[-\d.]+')) {
    $summary.Add('  ' + $m.Value)
  }
}

elseif ($Mode -eq 'adjust2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # Fresh Adjust page row centres (label text, x 2210..2450): Temperature 403,
  # Tint 466, Saturation 526, Lightness 589, Exposure 651, Brightness 715,
  # Contrast 774, Highlights 838, Shadows 898, Whites 960, Blacks 1021,
  # Sharpen 1150, Fade 1212, Vignette 1276.
  Click 2653 203 900
  Swipe 2630 526 2690 526 700
  Swipe 2630 1150 2690 1150 700
  Swipe 2630 1276 2690 1276 700
  Shot 'r100-adjust2-01'
  $null = SavedProject
  $text = (Get-Content -LiteralPath "$env:TEMP\r100saved.json" -Raw -Encoding UTF8)
  foreach ($m in [regex]::Matches($text, '"[a-zA-Z]*(saturation|sharpen|vignette)[a-zA-Z]*"\s*:\s*[-\d.]+')) {
    $summary.Add('  ' + $m.Value)
  }
}

elseif ($Mode -eq 'blend') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Basic page rows (label centres): Opacity 1148, Rate 833, Mode 1210.
  Swipe 2630 1148 2690 1148 700
  Swipe 2630 833 2680 833 700
  Shot 'r100-blend-01'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity) speed $($c0.speed)->$($c1.speed) scale $($c1.scale)")
}

elseif ($Mode -eq 'blend2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The steppers either side of the keyframe diamond: right chevron ~2825,
  # left ~2762, on the Opacity row at y=1150.
  Click 2825 1150 400
  Click 2825 1150 400
  Click 2825 1150 400
  Shot 'r100-blend2-01-stepped'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  # And the Adjust page's Exposure field, known to scrub, as a control: if
  # this one moves and Opacity did not, the difference is the row not the run.
  Click 2653 203 900
  Swipe 2630 651 2690 651 700
  $s2 = SavedProject
  $c2 = @($s2.clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity)")
  $summary.Add("control: exposure now in saved filter chain? " + ((Get-Content -LiteralPath "$env:TEMP\r100saved.json" -Raw) -match '"exposure"'))
}

elseif ($Mode -eq 'blend3') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  Swipe 2600 1150 2700 1150 1200
  Shot 'r100-blend3-01'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  Swipe 2600 833 2700 833 1200
  Shot 'r100-blend3-02-rate'
  $s2 = SavedProject
  $c2 = @($s2.clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity) speed $($c0.speed)->$($c2.speed)")
}

elseif ($Mode -eq 'blend4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Type into the field instead of scrubbing it. Keycodes: 6=7, 0=11, Enter=28.
  Click 2650 1150 600
  Chord 29 30 300
  & $Hdc shell uinput -K -d 7 -i 40 -u 7 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 11 -i 40 -u 11 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r100-blend4-01-typed'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity)")
}

elseif ($Mode -eq 'speed') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Rate field (Basic page, y=833): type 2. Keycodes 2=3, Enter=28.
  Click 2650 833 600
  Chord 29 30 300
  & $Hdc shell uinput -K -d 3 -i 40 -u 3 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r100-speed-01'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
}

elseif ($Mode -eq 'speed2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The Rate field sits against the trailing edge (box 2690..2830, y=801),
  # not at the 2630 column the taller fields use.
  Click 2740 801 600
  Chord 29 30 300
  & $Hdc shell uinput -K -d 3 -i 40 -u 3 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r100-speed2-01'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed)")
}

elseif ($Mode -eq 'speed3') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The Rate box is 2688..2842 x 760..792 (measured on r100-speed2-01),
  # so its middle is (2740, 776) - the label centre sits lower than the box.
  Click 2740 776 600
  Chord 29 30 300
  & $Hdc shell uinput -K -d 3 -i 40 -u 3 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r100-speed3-01'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed)")
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
