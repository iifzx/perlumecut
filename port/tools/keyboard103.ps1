param(
  [ValidateSet('probe','scan','scan2','hit','chip','panel','enhance','text2','type1','type2','type3','pad','pad2','pad3','shape','shape2','shape3','shape4','shape5','trans','trans2')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r103'
)

# r103: why a text clip on the lanes answers no press. The r102 finding was
# that the card is drawn (900..1010 x 1635..1692) and a click on it selects
# nothing, while a video clip one row below selects at once.
#
# The selection count is read from the probe, not from a screenshot: any
# resolved chord calls `note_selection` before it dispatches, so Ctrl+S
# (save) publishes the live selection. `scan` sweeps candidate points and
# prints the count each one leaves behind.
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
$LogFile = Join-Path $OutDir "r103-$Mode.log"
$SummaryFile = Join-Path $OutDir "r103-$Mode-summary.txt"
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
function ClickRow([string]$text) {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r103layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r103layout.json "$env:TEMP\r103layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r103layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
function ClickButtonAny([string[]]$texts, [int]$wait = 800, [string]$bundle = '') {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $target = if ($bundle) { " -b $bundle" } else { '' }
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r103layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r103layout.json "$env:TEMP\r103layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r103layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r103layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r103layout.json "$env:TEMP\r103layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r103layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not (FindNode $layout $Folder $false)) {
    & $Hdc shell 'uitest uiInput doubleClick 584 579' | Out-Null
    Start-Sleep -Milliseconds 2000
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
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r103saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r103saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
# Selection as the probe sees it: Ctrl+S resolves "save", which publishes the
# live counts before it saves.
function SelectionCount {
  Chord 29 31 1200
  $line = Probe
  return (StatInt $line 'selection_count')
}
function DropTitle {
  Click 258 120 1200
  Swipe 335 307 900 1700 1200
  Start-Sleep -Milliseconds 1600
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

if ($Mode -eq 'probe') {
  CleanStart
  OpenProject | Out-Null
  Click 450 1750 900
  Shot 'r103-probe-video'
}

elseif ($Mode -eq 'scan') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Shot 'r103-scan-00-dropped'
  $saved = SavedProject
  $summary.Add("clips=" + (($saved.timelines[0].clips | ForEach-Object { "$($_.kind)@$($_.start)" }) -join ','))
  # Sanity: the video clip one row down must select.
  Click 450 1750 900
  $summary.Add("video y=1750 selection=$(SelectionCount)")
  Click 2500 1500 700
  $summary.Add("empty y=1500 selection=$(SelectionCount)")
  foreach ($y in 1600,1614,1628,1642,1656,1670,1684,1698,1712,1726,1740) {
    Click 955 $y 700
    $count = SelectionCount
    $summary.Add("x=955 y=$y selection=$count")
    if ($count -gt 0) { Shot "r103-scan-hit-$y"; break }
  }
}

elseif ($Mode -eq 'scan2') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Shot 'r103-scan2-00'
  foreach ($p in @(@(955,1642),@(955,1642),@(955,1652),@(955,1660),@(955,1670),@(955,1680),@(955,1690),@(930,1665),@(990,1665))) {
    Click $p[0] $p[1] 1400
    $summary.Add("x=$($p[0]) y=$($p[1]) selection=$(SelectionCount)")
  }
  Shot 'r103-scan2-01'
}

elseif ($Mode -eq 'hit') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Shot 'r103-hit-00'
  Click 955 1664 1200
  $summary.Add("centre selection=$(SelectionCount)")
  Shot 'r103-hit-01'
}

elseif ($Mode -eq 'chip') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  # The strip's own label and mark, at its left end.
  foreach ($p in @(@(920,1660),@(940,1655),@(960,1665),@(990,1660))) {
    Click $p[0] $p[1] 700
    $summary.Add("x=$($p[0]) y=$($p[1]) selection=$(SelectionCount)")
  }
  Shot 'r103-chip-01'
}

elseif ($Mode -eq 'panel') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  # r103-scan: the strip answers a press at (955,1642) and not at 1664, so the
  # card is a ~17px bar at the top of its row, not the 57px blob r102 measured.
  Click 955 1642 1400
  Shot 'r103-panel-01-selected'
  $summary.Add("selection=$(SelectionCount)")
  Shot 'r103-panel-02'
}

elseif ($Mode -eq 'enhance') {
  CleanStart
  OpenProject | Out-Null
  # A press right after a drop is eaten (r103-scan), so nothing is dropped
  # here: the video clip is clicked straight off the fixture.
  Click 450 1750 900
  Click 2655 112 900
  Shot 'r103-enhance-00-audio'
  # r102 measured the closed rows: Normalize 882 / Reduce noise 989 /
  # Enhance voice 1097, all at x=2813.
  Click 2813 1097 1500
  Shot 'r103-enhance-01-clicked'
  Start-Sleep -Seconds 3
  Shot 'r103-enhance-02-after'
  $saved = SavedProject
  $c = @($saved.timelines[0].clips | Sort-Object start)[0]
  $summary.Add("filters=" + (($c.filters | ForEach-Object { $_.id }) -join ','))
  $summary.Add("audio=" + ($c.audio | ConvertTo-Json -Compress -Depth 4))
}

elseif ($Mode -eq 'text2') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  # The first press after a drop never reaches the lanes (r103-scan2: the
  # same point answers 0 and then 1), so the card is pressed twice.
  Click 955 1642 900
  Click 955 1642 1300
  Shot 'r103-text2-01-selected'
  $summary.Add("selection=$(SelectionCount)")
  $before = SavedProject
  $t0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("before fontSize=$($t0.text.fontSize) content=$($t0.text.content)")
  # Typography -> Size field, physical (2739,781); no Ctrl+A (docs/91).
  Click 2739 781 1500
  & $Hdc shell uinput -K -d 2 -i 80 -u 2 -i 120 | Out-Null
  Start-Sleep -Milliseconds 300
  & $Hdc shell uinput -K -d 3 -i 80 -u 3 -i 120 | Out-Null
  Start-Sleep -Milliseconds 300
  & $Hdc shell uinput -K -d 28 -i 80 -u 28 -i 120 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r103-text2-02-typed'
  $after = SavedProject
  $t1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("after fontSize=$($t1.text.fontSize)")
}

elseif ($Mode -eq 'type1') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  $summary.Add("selection=$(SelectionCount)")
  Shot 'r103-type1-01-selected'
  # Typography -> Size. A single digit, so a crash here is the field's, not
  # the commit's.
  Click 2739 781 1500
  Shot 'r103-type1-02-focused'
  & $Hdc shell uinput -K -d 2 -i 80 -u 2 -i 120 | Out-Null
  Start-Sleep -Milliseconds 600
  Shot 'r103-type1-03-typed'
  $summary.Add("pid after digit=$((AppPid))")
  & $Hdc shell uinput -K -d 28 -i 80 -u 28 -i 120 | Out-Null
  Start-Sleep -Milliseconds 1200
  Shot 'r103-type1-04-entered'
  $summary.Add("pid after enter=$((AppPid))")
}

elseif ($Mode -eq 'type2') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  $before = SavedProject
  $t0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  Click 2739 781 1500
  # OHOS digit codes, not Linux: 2001 is '1'. Linux 2 is OHOS BACK, which
  # is what sent the app home in r103-type1 (onBackPressed, not a crash).
  & $Hdc shell uinput -K -d 2001 -i 80 -u 2001 -i 120 | Out-Null
  Start-Sleep -Milliseconds 400
  & $Hdc shell uinput -K -d 2002 -i 80 -u 2002 -i 120 | Out-Null
  Start-Sleep -Milliseconds 400
  Shot 'r103-type2-01-typed'
  & $Hdc shell uinput -K -d 2054 -i 80 -u 2054 -i 120 | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r103-type2-02-entered'
  $after = SavedProject
  $t1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("fontSize $($t0.text.fontSize)->$($t1.text.fontSize)")
}

elseif ($Mode -eq 'type3') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  $before = SavedProject
  $t0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  Click 2739 781 1500
  # uinput keys reach the IME, not the field; `uitest uiInput inputText`
  # types into the focused box the way the soft keyboard would.
  & $Hdc shell "uitest uiInput inputText 2739 781 12" | Out-Null
  Start-Sleep -Milliseconds 900
  Shot 'r103-type3-01-typed'
  $after = SavedProject
  $t1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("fontSize $($t0.text.fontSize)->$($t1.text.fontSize)")
}

elseif ($Mode -eq 'pad') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  Click 2739 781 1500
  # The soft keyboard is the only path the keys take: `uinput` and
  # `uiInput inputText` both die at the IME window (r103-type2/type3 left
  # the box at 9). Its 123 key sits at (312,1787).
  Click 312 1787 900
  Shot 'r103-pad-01-digits'
}

elseif ($Mode -eq 'pad2') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  $before = SavedProject
  $t0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  Click 2739 781 1500
  Click 312 1787 900
  Click 192 1221 700
  Click 421 1221 700
  Shot 'r103-pad2-01-digits'
  Click 2587 1784 1200
  Shot 'r103-pad2-02-done'
  $after = SavedProject
  $t1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("fontSize $($t0.text.fontSize)->$($t1.text.fontSize)")
}

elseif ($Mode -eq 'pad3') {
  CleanStart
  OpenProject | Out-Null
  DropTitle
  Click 955 1642 900
  Click 955 1642 1300
  $before = SavedProject
  $t0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  Click 2739 781 1500
  Click 312 1787 900
  Click 192 1221 700
  Click 421 1221 700
  # A NumberField commits when it loses focus; the digits alone changed
  # nothing in the document (r103-pad2 saved 0.09).
  Click 1500 700 900
  Shot 'r103-pad3-01-blurred'
  $after = SavedProject
  $t1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'text' })[0]
  $summary.Add("fontSize $($t0.text.fontSize)->$($t1.text.fontSize) content=$($t1.text.content)")
}

elseif ($Mode -eq 'shape') {
  CleanStart
  OpenProject | Out-Null
  # The tab row holds five pages; the ">" at (600,127) scrolls the rest in.
  Click 600 127 900
  Shot 'r103-shape-01-overflow'
}

elseif ($Mode -eq 'shape2') {
  CleanStart
  OpenProject | Out-Null
  Click 600 127 700
  Click 600 127 900
  Shot 'r103-shape2-01-tabs'
}

elseif ($Mode -eq 'shape3') {
  CleanStart
  OpenProject | Out-Null
  # Shapes are the Stickers tab's one shelf (ui/workspace/media-pane.slint
  # 2277), not a tab of their own.
  Click 424 127 900
  Shot 'r103-shape3-01-shelf'
  Swipe 347 480 900 1700 1400
  Start-Sleep -Milliseconds 1200
  Shot 'r103-shape3-02-dropped'
  Click 955 1642 900
  Click 955 1642 1300
  Shot 'r103-shape3-03-selected'
  $saved = SavedProject
  $summary.Add("kinds=" + (($saved.timelines[0].clips | ForEach-Object { $_.kind }) -join ','))
  $summary.Add("selection=$(SelectionCount)")
}

elseif ($Mode -eq 'shape4') {
  CleanStart
  OpenProject | Out-Null
  Click 424 127 900
  Swipe 347 480 900 1700 1400
  Start-Sleep -Milliseconds 1200
  Click 955 1642 900
  Click 955 1642 1300
  # Vector Image -> Figure dropdown, at the head of the Figure row.
  Click 2616 339 900
  Shot 'r103-shape4-01-figures'
}

elseif ($Mode -eq 'shape5') {
  CleanStart
  OpenProject | Out-Null
  Click 424 127 900
  Swipe 347 480 900 1700 1400
  Start-Sleep -Milliseconds 1200
  Click 955 1642 900
  Click 955 1642 1300
  $before = SavedProject
  $b0 = @($before.timelines[0].clips | Where-Object { $_.kind -eq 'shape' })[0]
  Click 2616 339 900
  # The open menu runs Square, Circle, Triangle, Polygon, Star... at 56px a
  # row from y=350; Star is the fifth (y=512).
  Click 2500 512 1000
  Shot 'r103-shape5-01-star'
  $after = SavedProject
  $b1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'shape' })[0]
  $summary.Add("figure $($b0.shape.figure)->$($b1.shape.figure)")
}

elseif (($Mode -eq 'trans') -or ($Mode -eq 'trans2')) {
  CleanStart
  OpenProject | Out-Null
  # Fifth tab is Transitions; a click on a card lays it on the nearest cut and
  # selects it (r98), which is the Filter panel's Layer tab.
  Click 552 120 1000
  Shot 'r103-trans2-01-page'
  Click 347 387 1600
  Shot 'r103-trans2-02-laid'
  $laid = SavedProject
  $summary.Add("kinds=" + (($laid.timelines[0].clips | ForEach-Object { $_.kind }) -join ','))
  $tr = @($laid.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })[0]
  $summary.Add("before=" + ($tr.transition | ConvertTo-Json -Compress -Depth 4))
  # Strength slider spans x 2347..2747 at y=338; drag its knob left.
  Swipe 2740 338 2400 338 1200
  Shot 'r103-trans2-03-strength'
  # Ramp in, the same bar at y=485.
  Swipe 2360 485 2560 485 1200
  Shot 'r103-trans2-04-ramp'
  $after = SavedProject
  $tr1 = @($after.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })[0]
  $summary.Add("after=" + ($tr1.transition | ConvertTo-Json -Compress -Depth 4))
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
