param(
  [ValidateSet('probe', 'rate', 'rate2', 'rate3', 'rate4', 'opacity', 'opacity2', 'blend', 'blend2', 'flip', 'size', 'size2', 'canvas', 'curve', 'curve2', 'curve3', 'scroll', 'lower', 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r101'
)

# r101: inspector Basic/Blend closure (mute / visibility / lock). The first two write the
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
$LogFile = Join-Path $OutDir "r101-$Mode.log"
$SummaryFile = Join-Path $OutDir "r101-$Mode-summary.txt"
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r101layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r101layout.json "$env:TEMP\r101layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r101layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r101layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r101layout.json "$env:TEMP\r101layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r101layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r101layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r101layout.json "$env:TEMP\r101layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r101layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r101saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r101saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r101saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r101saved.json" -Raw -Encoding UTF8)
}


$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

$clipMidX = 450; $clipMidY = 1750

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-probe-basic'
  $saved = SavedProject
  $c = @($saved.clips | Sort-Object start)[0]
  $summary.Add("c4 speed=$($c.speed) duration=$($c.duration) opacity=$($c.opacity) scale=$($c.scale)")
}

elseif ($Mode -eq 'rate') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The Rate box is 2687..2805 x 808..857 on r101-probe-basic.png, so the
  # middle is (2745, 832). r100 clicked 2650,833 and 2740,776 - both outside.
  Click 2745 832 600
  Chord 29 30 300
  & $Hdc shell uinput -K -d 3 -i 40 -u 3 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r101-rate-01-typed'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
  if ([Math]::Abs($c1.speed - 2) -gt 0.01) { $summary.Add('FAIL the typed rate did not take') }
}

elseif ($Mode -eq 'rate2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  Swipe 2700 832 2760 832 900
  Shot 'r101-rate2-01-scrubbed'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
}

elseif ($Mode -eq 'rate4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Click the Rate box, then nudge with Up (KEY_UP=103) three times: the
  # field's own key handler steps by `step` and writes on every step.
  Click 2700 832 700
  Shot 'r101-rate4-01-focused'
  for ($i = 0; $i -lt 3; $i++) {
    & $Hdc shell uinput -K -d 103 -i 40 -u 103 -i 60 | Out-Null
    Start-Sleep -Milliseconds 150
  }
  Start-Sleep -Milliseconds 700
  Shot 'r101-rate4-02-nudged'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
}

elseif ($Mode -eq 'rate3') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Does the Rate field take focus at all? Photograph each attempt.
  Click 2700 832 600
  Shot 'r101-rate3-01-click-left'
  Click 2740 820 600
  Shot 'r101-rate3-02-click-high'
  & $Hdc shell 'uitest uiInput doubleClick 2740 832' | Out-Null
  Start-Sleep -Milliseconds 800
  Shot 'r101-rate3-03-double'
  Chord 29 30 300
  & $Hdc shell uinput -K -d 3 -i 40 -u 3 -i 40 | Out-Null
  & $Hdc shell uinput -K -d 28 -i 40 -u 28 -i 40 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r101-rate3-04-typed'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
}

elseif ($Mode -eq 'opacity') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The Opacity field is 2580..2691 x 1124..1173: scrub inside it to the right.
  Swipe 2600 1148 2690 1148 900
  Shot 'r101-opacity-01-scrubbed'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity)")
}

elseif ($Mode -eq 'opacity2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Same row, scrub left: if the row is inert nothing moves either way.
  Swipe 2650 1148 2540 1148 900
  Shot 'r101-opacity2-01-scrubbed-left'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity)")
}

elseif ($Mode -eq 'blend') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  Shot 'r101-blend-00-before'
  # The Blend Mode select occupies the row at y=1210 (2479..2813).
  Click 2640 1210 800
  Shot 'r101-blend-01-menu'
}

elseif ($Mode -eq 'blend2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Open the Mode select at y=1210, then pick Multiply (the menu's second
  # row, photographed by r101-blend-01-menu.png at y=1316).
  Click 2640 1210 700
  Click 2600 1316 700
  Shot 'r101-blend2-01-multiply'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("blend '$($c0.blend)'->'$($c1.blend)'")
}

elseif ($Mode -eq 'flip') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Flip vertical switch on the row under Mode (y=1336); the switch sits at
  # the trailing edge of the row.
  Click 2790 1336 700
  Shot 'r101-flip-01-vertical'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("flipV $($c0.flipV)->$($c1.flipV) flipH $($c1.flipH)")
}

elseif ($Mode -eq 'size') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Size row at y=709: Fill on the right (2622..2838), Fit on the left.
  Click 2730 709 900
  Shot 'r101-size-01-fill'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("scale $($c0.scale)->$($c1.scale) offsetX $($c0.offsetX)->$($c1.offsetX) offsetY $($c0.offsetY)->$($c1.offsetY)")
}

elseif ($Mode -eq 'size2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # Shrink first, so Fit/Fill has somewhere to come back from.
  Swipe 2600 343 2555 343 900
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Shot 'r101-size2-01-shrunk'
  # Then Fill (trailing button on the Size row).
  Click 2730 709 900
  Shot 'r101-size2-02-filled'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("scale 1.0->$($c1.scale)->$($c2.scale) offsetX 0->$($c2.offsetX) offsetY 0->$($c2.offsetY)")
}

elseif ($Mode -eq 'canvas', 'curve', 'curve2', 'curve3', 'scroll', 'lower', 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # Canvas section header at y=936 - open it.
  Click 2260 936 800
  Shot 'r101-canvas-01-open'
}

elseif ($Mode -eq 'curve') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  Shot 'r101-curve-00-constant'
  # The Speed row's segmented control: Constant (2394..2450), Curve (2450..2480).
  Click 2465 772 1000
  Shot 'r101-curve-01-curve'
  $s1 = SavedProject
  $c1 = @($s1.clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) curve=" + ($s1.clips[0].speedCurve | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'curve2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Click 2465 772 900
  Shot 'r101-curve2-00'
  # The graph's 0% handle sits at 1x, (2360,1070); pull it up to ~1.5x.
  Swipe 2360 1070 2360 1050 900
  $s1 = SavedProject
  Shot 'r101-curve2-01-point'
  # Bends: smooth (2395..2455) / straight (2455..2485) at y=1375.
  Click 2470 1375 900
  Shot 'r101-curve2-02-straight'
  $s2 = SavedProject
  $summary.Add("curve1=" + ($s1.clips[0].speedCurve | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("curve2=" + ($s2.clips[0].speedCurve | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'curve3', 'scroll', 'lower', 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Click 2465 772 900
  Shot 'r101-curve3-00'
  # Shape select sits under Speed at y=834; open it and photograph the list.
  Click 2600 834 800
  Shot 'r101-curve3-01-shapes'
  Click 2600 900 900
  Shot 'r101-curve3-02-picked'
  $s1 = SavedProject
  # And a big pull on the 0% handle, to see the graph take a drag.
  Swipe 2360 1070 2360 960 900
  Shot 'r101-curve3-03-pulled'
  $s2 = SavedProject
  $summary.Add("picked=" + ($s1.clips[0].speedCurve | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("pulled=" + ($s2.clips[0].speedCurve | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'scroll', 'lower', 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-scroll-00'
  # The inspector scrolls inside its own pane: drag up inside the column.
  for ($i = 1; $i -le 4; $i++) {
    Swipe 2500 1750 2500 1250 800
    Start-Sleep -Milliseconds 500
    Shot "r101-scroll-0$i"
  }
}

elseif ($Mode -eq 'lower', 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-lower-00'
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Stabilize's Tripod switch (row y=1605, switch at the trailing edge).
  Click 2790 1605 900
  Shot 'r101-lower-01-tripod'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Remove background: Auto removal row at y=1751.
  Click 2400 1751 1200
  Shot 'r101-lower-02-autorbg'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("tripod " + ($c0.stabilize | ConvertTo-Json -Compress -Depth 3) + " -> " + ($c1.stabilize | ConvertTo-Json -Compress -Depth 3))
  $summary.Add("cutout " + ($c2.cutout | ConvertTo-Json -Compress -Depth 3))
}

elseif ($Mode -eq 'stab', 'stab2', 'crop', 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Tripod is on already? read it first, then flip it.
  $was = "$($c0.stabilize.tripod)"
  Click 2790 1605 1200
  Shot 'r101-stab-01-tripod'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Smoothness field (right column, row y=1482).
  Swipe 2700 1482 2740 1482 900
  Shot 'r101-stab-02-smoothness'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("tripod was=$was now=" + ($c1.stabilize | ConvertTo-Json -Compress -Depth 3))
  $summary.Add("smoothness now=" + ($c2.stabilize | ConvertTo-Json -Compress -Depth 3))
}

elseif ($Mode -eq 'stab2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # The Stabilize section's own switch (the rounded box left of the title).
  Click 2285 1415 1500
  Shot 'r101-stab2-01-on'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Then Tripod.
  Click 2790 1605 1200
  Shot 'r101-stab2-02-tripod'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("after switch=" + ($c1.stabilize | ConvertTo-Json -Compress -Depth 3))
  $summary.Add("after tripod=" + ($c2.stabilize | ConvertTo-Json -Compress -Depth 3))
}

elseif ($Mode -eq 'crop') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Crop section sits under Remove background; scroll the inspector once to
  # bring it into view and photograph where it landed.
  Swipe 2500 1750 2500 1250 900
  Shot 'r101-crop-01-scrolled'
}

elseif ($Mode -eq 'scroll3', 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  for ($i = 1; $i -le 3; $i++) {
    # Drag up over the label column, well away from any field or switch.
    Swipe 2180 1780 2180 1180 900
    Start-Sleep -Milliseconds 600
    Shot "r101-scroll3-0$i"
  }
}

elseif ($Mode -eq 'scroll4', 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # docs/82: the inspector scrolls from the empty strip right of the fields,
  # 2700,1750 up 800 to 2700,950.
  Swipe 2700 1750 2700 950 1000
  Start-Sleep -Milliseconds 800
  Shot 'r101-scroll4-01'
  Swipe 2700 1750 2700 950 1000
  Start-Sleep -Milliseconds 800
  Shot 'r101-scroll4-02'
  Swipe 2700 1750 2700 950 1000
  Start-Sleep -Milliseconds 800
  Shot 'r101-scroll4-03'
}

elseif ($Mode -eq 'scroll5', 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-scroll5-00'
  # Candidate strips, each tried on its own so a change can be attributed.
  Swipe 2855 1750 2855 950 1000
  Shot 'r101-scroll5-01-x2855'
  & $Hdc shell 'uitest uiInput fling 2855 1750 2855 950 1200 40' | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r101-scroll5-02-fling'
  Swipe 2150 500 2150 1400 1000
  Shot 'r101-scroll5-03-down'
}

elseif ($Mode -eq 'scroll6', 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  for ($i = 1; $i -le 4; $i++) {
    Swipe 2855 1750 2855 950 1000
    Start-Sleep -Milliseconds 500
    Shot "r101-scroll6-0$i"
  }
}

elseif ($Mode -eq 'scroll7', 'canvas2', 'canvas3', 'adjust', 'adjust2', 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  for ($i = 1; $i -le 4; $i++) {
    & $Hdc shell 'uitest uiInput fling 2855 1750 2855 700 2000 60' | Out-Null
    Start-Sleep -Milliseconds 900
    Shot "r101-scroll7-0$i"
  }
}

elseif ($Mode -eq 'canvas2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Canvas is open by default; its Background select is the row at y=1001.
  Click 2600 1001 800
  Shot 'r101-canvas2-01-list'
}

elseif ($Mode -eq 'canvas3') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Click 2600 1001 700
  # Color is the menu's third row (None 1063 / Blur 1110 / Color 1156 / Image 1202).
  Click 2600 1156 900
  Shot 'r101-canvas3-01-color'
  $s1 = SavedProject
  $summary.Add("backdrop=" + ($s1.clips[0].backdrop | ConvertTo-Json -Compress -Depth 4))
  # Whatever the Color row added, a swatch should now sit under Background.
  Click 2600 1060 800
  Shot 'r101-canvas3-02-picker'
}

elseif ($Mode -eq 'adjust') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # The Adjust tab, then photograph the whole column.
  Click 2653 203 900
  Shot 'r101-adjust-01-top'
  Swipe 2855 1750 2855 950 1000
  Shot 'r101-adjust-02-mid'
  Swipe 2855 1750 2855 950 1000
  Shot 'r101-adjust-03-low'
}

elseif ($Mode -eq 'adjust2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2653 203 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Lift wheel centre (2338,1387); drag the puck up-right.
  Swipe 2338 1387 2380 1345 900
  Shot 'r101-adjust2-01-lift'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Curves: the Luma graph under the Wheels (points near y=1830).
  Swipe 2400 1800 2400 1750 900
  Shot 'r101-adjust2-02-curve'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("effects0=" + ($c0.videoEffects | ConvertTo-Json -Compress -Depth 5))
  $summary.Add("effects1=" + ($c1.videoEffects | ConvertTo-Json -Compress -Depth 5))
  $summary.Add("effects2=" + ($c2.videoEffects | ConvertTo-Json -Compress -Depth 5))
}

elseif ($Mode -eq 'adjust3', 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2653 203 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Measured from r101-adjust2-01-lift.png: Lift puck (2346,1448),
  # Gamma (2546,1470), Gain (2745,1450).
  Swipe 2346 1448 2392 1404 900
  Shot 'r101-adjust3-01-lift'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Swipe 2745 1450 2790 1470 900
  Shot 'r101-adjust3-02-gain'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("effects1=" + ($c1.videoEffects | ConvertTo-Json -Compress -Depth 5))
  $summary.Add("effects2=" + ($c2.videoEffects | ConvertTo-Json -Compress -Depth 5))
}

elseif ($Mode -eq 'adjust4', 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2653 203 900
  Swipe 2855 1750 2855 950 1000
  Start-Sleep -Milliseconds 700
  Shot 'r101-adjust4-01-scrolled'
}

elseif ($Mode -eq 'scroll8', 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-scroll8-00'
  # A slow drag (3000 ms) on the empty strip: the swipe at 400 ms may be
  # outrunning the scroll's own step.
  & $Hdc shell 'uitest uiInput drag 2855 1750 2855 950 3000' | Out-Null
  Start-Sleep -Milliseconds 1200
  Shot 'r101-scroll8-01-dragslow'
  # Two short swipes instead of one long one.
  Swipe 2855 1700 2855 1450 700
  Swipe 2855 1700 2855 1450 700
  Start-Sleep -Milliseconds 700
  Shot 'r101-scroll8-02-shortx2'
  # PageDown with the column focused.
  Click 2200 1700 400
  & $Hdc shell uinput -K -d 109 -i 40 -u 109 -i 60 | Out-Null
  Start-Sleep -Milliseconds 800
  Shot 'r101-scroll8-03-pagedown'
}

elseif ($Mode -eq 'scroll9', 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r101-scroll9-00'
  # The bar lives on the panel's trailing edge; drag the thumb itself.
  for ($i = 1; $i -le 3; $i++) {
    & $Hdc shell 'uitest uiInput drag 2866 1700 2866 1100 1200' | Out-Null
    Start-Sleep -Milliseconds 900
    Shot "r101-scroll9-0$i"
  }
}

elseif ($Mode -eq 'crop2', 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # Fold the sections already covered, so Crop and Mask rise into view
  # without fighting the scroll.
  Click 2200 273 500
  Shot 'r101-crop2-00-transform-folded'
  Click 2260 430 500
  Shot 'r101-crop2-01-canvas-folded'
  Click 2200 640 500
  Shot 'r101-crop2-02-blend-folded'
}

elseif ($Mode -eq 'crop3', 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  # SectionHeader: the chevron sits at the trailing edge, not by the label.
  Click 2760 273 600
  Shot 'r101-crop3-01-chevron'
  Click 2760 936 600
  Shot 'r101-crop3-02-canvas'
  Click 2760 1083 600
  Shot 'r101-crop3-03-blend'
  Click 2760 1415 600
  Shot 'r101-crop3-04-stabilize'
}

elseif ($Mode -eq 'crop4', 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Fold Transform (chevron at the trailing edge) - with it folded the whole
  # Basic page fits and Crop's four edges come into view.
  Click 2760 273 700
  Shot 'r101-crop4-00'
  # Left row y=1515, Right y=1657, Bottom y=1727; the value column is 2683..2820.
  Swipe 2700 1515 2745 1515 900
  Shot 'r101-crop4-01-left'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Swipe 2700 1727 2745 1727 900
  Shot 'r101-crop4-02-bottom'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("crop0=" + ($c0.crop | ConvertTo-Json -Compress))
  $summary.Add("crop1=" + ($c1.crop | ConvertTo-Json -Compress))
  $summary.Add("crop2=" + ($c2.crop | ConvertTo-Json -Compress))
}

elseif ($Mode -eq 'crop5', 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Click 2760 273 700
  # Crop's header sits at y=1535 with Transform folded; open it.
  Click 2200 1535 700
  Shot 'r101-crop5-00-open'
  # Four rows follow at ~71 px pitch: Left 1600 / Top 1671 / Right 1742 / Bottom 1813.
  Swipe 2700 1600 2745 1600 900
  Shot 'r101-crop5-01-left'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Mask's six shapes live on the row above Crop: triangle/trapezoid/circle/
  # rectangle/heart/star at x 2295/2365/2425/2485/2540/2605, y=1452.
  Click 2605 1452 900
  Shot 'r101-crop5-02-mask-star'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("crop=" + ($c1.crop | ConvertTo-Json -Compress))
  $summary.Add("mask1=" + ($c1.mask | ConvertTo-Json -Compress -Depth 3) + " mask2=" + ($c2.mask | ConvertTo-Json -Compress -Depth 3))
}

elseif ($Mode -eq 'tabs', 'animate', 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # Basic / Enhance / Adjust / Animate are at x 2327/2490/2653/2792, y=203.
  Click 2490 203 900
  Shot 'r101-tab-enhance'
  Click 2792 203 900
  Shot 'r101-tab-animate'
}

elseif ($Mode -eq 'animate') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2792 203 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # The In row's Fade card is the second tile (2553,427); In/Out/Loop sit at y=290.
  Click 2553 427 900
  Shot 'r101-animate-01-fade'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Then Out, and Slide Left there.
  Click 2650 290 600
  Shot 'r101-animate-02-out'
  Click 2553 427 900
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("motion0=" + ($c0.motion | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("motion1=" + ($c1.motion | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("motion2=" + ($c2.motion | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'enhance', 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2490 203 900
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  Shot 'r101-enhance-00'
  # Strength field (2742,520) then the Enhance button (2773,580).
  Swipe 2700 520 2730 520 800
  Click 2773 580 4000
  Shot 'r101-enhance-01-clicked'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("enhance=" + ($c1.enhance | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'enhance2') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2490 203 900
  # The section switch (rounded box left of the "Enhance" title).
  Click 2275 272 1200
  Shot 'r101-enhance2-01-on'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Now the Enhance button (2711..2841 x 565..610).
  Click 2773 585 9000
  Shot 'r101-enhance2-02-ran'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("after switch=" + ($c1.enhance | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("after run=" + ($c2.enhance | ConvertTo-Json -Compress -Depth 4))
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
