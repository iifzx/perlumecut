param(
  [ValidateSet('probe','typeA','typeB','filter','audio','audio2','sound','sound2','sound3','sound4','text','text2','text3','text4','pane','text5','text6','text7','text8','diag','text9','text10')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r102'
)

# r102: inspector Basic/Blend closure (mute / visibility / lock). The first two write the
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
$LogFile = Join-Path $OutDir "r102-$Mode.log"
$SummaryFile = Join-Path $OutDir "r102-$Mode-summary.txt"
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r102layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r102layout.json "$env:TEMP\r102layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r102layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r102layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r102layout.json "$env:TEMP\r102layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r102layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r102layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r102layout.json "$env:TEMP\r102layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r102layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r102saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r102saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r102saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r102saved.json" -Raw -Encoding UTF8)
}



$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

$clipMidX = 450; $clipMidY = 1750

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r102-probe'
}

elseif ($Mode -eq 'typeA') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Rate field at (2745,832). Click focuses and selects all on its own; wait
  # long enough for the input connection, then type without Ctrl+A.
  Click 2745 832 1500
  Shot 'r102-typeA-01-focused'
  & $Hdc shell uinput -K -d 4 -i 80 -u 4 -i 120 | Out-Null
  Start-Sleep -Milliseconds 400
  Shot 'r102-typeA-02-typed'
  & $Hdc shell uinput -K -d 28 -i 80 -u 28 -i 120 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r102-typeA-03-entered'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("speed $($c0.speed)->$($c1.speed) duration $($c0.duration)->$($c1.duration)")
}

elseif ($Mode -eq 'typeB') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Control: Opacity, known to take typing in r100 (keycodes 7, 0).
  Click 2635 1148 1500
  Shot 'r102-typeB-01-focused'
  & $Hdc shell uinput -K -d 7 -i 80 -u 7 -i 120 | Out-Null
  Start-Sleep -Milliseconds 300
  & $Hdc shell uinput -K -d 11 -i 80 -u 11 -i 120 | Out-Null
  Start-Sleep -Milliseconds 300
  & $Hdc shell uinput -K -d 28 -i 80 -u 28 -i 120 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r102-typeB-02-entered'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("opacity $($c0.opacity)->$($c1.opacity)")
}

elseif ($Mode -eq 'filter') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2327 203 700
  Shot 'r102-filter-00'
}

elseif ($Mode -eq 'audio','audio2','sound','sound2','sound3','sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # The Audio tab of the inspector is the second header row (y=120).
  Click 2384 120 900
  Shot 'r102-audio-01'
  Click 2650 120 900
  Shot 'r102-audio-02-video'
}

elseif ($Mode -eq 'audio2','sound','sound2','sound3','sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  # Video/Audio segmented control is the row above Basic at y=112
  # (Video 2383, Audio 2655).
  Click 2655 112 1200
  Shot 'r102-audio2-01-sound'
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Volume is the first fader on the Sound page.
  Shot 'r102-audio2-02'
}

elseif ($Mode -eq 'sound','sound2','sound3','sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2655 112 1200
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Volume Level rail runs 2280..2833 at y=332; pull the handle left.
  Swipe 2600 332 2450 332 900
  Shot 'r102-sound-01-volume'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  # Fade in value field (2417,548): scrubbing right raises it.
  Swipe 2400 548 2440 548 800
  Shot 'r102-sound-02-fadein'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  # Voice isolation switch (2797,633), then Reduce noise (2797,950).
  Click 2797 633 1000
  Shot 'r102-sound-03-voice'
  $c3 = @((SavedProject).clips | Sort-Object start)[0]
  Click 2797 950 1500
  Shot 'r102-sound-04-denoise'
  $c4 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("volume $($c0.volume)->$($c1.volume)  fadeIn $($c2.fadeIn)")
  $summary.Add("voice=" + ($c3.voice | ConvertTo-Json -Compress -Depth 3) + " filters=" + ($c4.filters | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'sound2','sound3','sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2655 112 1200
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Switches sit at x=2813 (measured on r102-sound-04): Voice isolation 654,
  # Normalize 882, Reduce noise 989, Enhance voice 1097.
  Click 2813 654 1200
  Shot 'r102-sound2-01-voice'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Click 2813 989 2000
  Shot 'r102-sound2-02-denoise'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  Click 2813 882 2000
  Shot 'r102-sound2-03-normalize'
  $c3 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("voice=" + ($c1.voice | ConvertTo-Json -Compress -Depth 3))
  $summary.Add("after denoise filters=" + ($c2.filters | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("after normalize filters=" + ($c3.filters | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'sound3','sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2655 112 1200
  $c0 = @((SavedProject).clips | Sort-Object start)[0]
  # Voice isolation expands the page, so touch the Treatments first, while
  # the rows still sit where r102-sound-04 measured them.
  Click 2813 882 2500
  Shot 'r102-sound3-01-normalize'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Click 2813 989 2500
  Shot 'r102-sound3-02-denoise'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("after normalize=" + ($c1.filters | ConvertTo-Json -Compress -Depth 4) + " / " + ($c1.voice | ConvertTo-Json -Compress -Depth 3))
  $summary.Add("after denoise=" + ($c2.filters | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'sound4') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Click 2655 112 1200
  # Reduce noise is the third switch (2813,989); the denoise pass takes a
  # while, so give it twelve seconds before the save reads the model.
  Click 2813 989 12000
  Shot 'r102-sound4-01-denoise'
  $c1 = @((SavedProject).clips | Sort-Object start)[0]
  Click 2813 1097 12000
  Shot 'r102-sound4-02-enhancevoice'
  $c2 = @((SavedProject).clips | Sort-Object start)[0]
  $summary.Add("after denoise=" + ($c1.filters | ConvertTo-Json -Compress -Depth 4))
  $summary.Add("after enhance voice=" + ($c2.filters | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'text','text2','text3','text4','pane','text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  Shot 'r102-text-00'
}

elseif ($Mode -eq 'text2','text3','text4','pane','text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1200
  Shot 'r102-text2-01-tab'
}

elseif ($Mode -eq 'text3','text4','pane','text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1200
  # Title preset card (335,307) dragged onto the timeline.
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1500
  Shot 'r102-text3-01-dropped'
  $saved = SavedProject
  $kinds = ($saved.timelines[0].clips | ForEach-Object { $_.kind }) -join ','
  $t = @($saved.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("kinds=$kinds tracks=" + (($saved.timelines[0].tracks | ForEach-Object { $_.id }) -join ','))
  $summary.Add("text0=" + ($t.text | ConvertTo-Json -Compress -Depth 5))
  # Then select it on the timeline and photograph the Text panel.
  $y = 1700
  Click 700 $y 1200
  Shot 'r102-text3-02-panel'
}

elseif ($Mode -eq 'text4','pane','text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1200
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1500
  # The title lands on T3; its card sits at (1110,1736).
  Click 1110 1736 1300
  Shot 'r102-text4-01-panel'
  $saved = SavedProject
  $t = @($saved.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("text0=" + ($t.text.content) + " size=" + ($t.text.fontSize))
}

elseif ($Mode -eq 'pane','text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  # The right pane was left showing DETAILS; its switcher is top-right.
  Shot 'r102-pane-00'
  Click 2793 112 900
  Shot 'r102-pane-01-menu'
}

elseif ($Mode -eq 'text5','text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 2793 112 700
  Click 2700 272 900
  Shot 'r102-text5-00'
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1500
  Shot 'r102-text5-01-dropped'
  Click 1110 1736 1400
  Shot 'r102-text5-02-selected'
}

elseif ($Mode -eq 'text6','text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1500
  # Measured on r102-text5-02: the title card is centred at (950,1680).
  Click 950 1680 1400
  Shot 'r102-text6-01-panel'
}

elseif ($Mode -eq 'text7','text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1800
  Shot 'r102-text7-01-right-after-drop'
  Click 910 1670 1200
  Shot 'r102-text7-02-click-left-edge'
  Chord 29 30 900
  Shot 'r102-text7-03-select-all'
}

elseif ($Mode -eq 'text8','diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1600
  # Card measured 1:1 at 815..915 x 1635..1675; centre (865,1655).
  Click 865 1655 1500
  Shot 'r102-text8-01-panel'
  $saved = SavedProject
  $summary.Add("clips=" + (($saved.timelines[0].clips | ForEach-Object { $_.kind }) -join ','))
}

elseif ($Mode -eq 'diag','text9','text10') {
  CleanStart
  $open = OpenProject
  Click 450 1750 1400
  Shot 'r102-diag-01-video-selected'
  Click 2793 112 700
  Shot 'r102-diag-02-menu'
  Click 2700 272 1200
  Shot 'r102-diag-03-inspector'
}

elseif ($Mode -eq 'text9','text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1600
  # Try the card's own text run rather than its centre.
  Click 850 1658 1200
  Shot 'r102-text9-01'
  Click 880 1668 1200
  Shot 'r102-text9-02'
  Click 905 1652 1200
  Shot 'r102-text9-03'
}

elseif ($Mode -eq 'text10') {
  CleanStart
  $open = OpenProject
  Click 258 120 1000
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1600
  # The title card spans 900..1010 x 1635..1692 (measured on r102-text9-01);
  # its centre is (955,1664).
  Click 955 1664 1500
  Shot 'r102-text10-01-panel'
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
