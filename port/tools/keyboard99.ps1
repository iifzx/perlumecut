param(
  [ValidateSet('probe', 'popups', 'tabs', 'size', 'delete', 'deleteok', 'drop', 'size2', 'size3')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r99'
)

# r99: the lane switches (mute / visibility / lock). The first two write the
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
$LogFile = Join-Path $OutDir "r99-$Mode.log"
$SummaryFile = Join-Path $OutDir "r99-$Mode-summary.txt"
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
  # long-press menu (r99-header-03 kept the menu open). `swipe` at 400 moves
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r99layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r99layout.json "$env:TEMP\r99layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r99layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r99layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r99layout.json "$env:TEMP\r99layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r99layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r99layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r99layout.json "$env:TEMP\r99layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r99layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r99saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r99saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r99saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r99saved.json" -Raw -Encoding UTF8)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

# Measured on r96-probe-open.png: the first clip card x=373..565, y=1710..1895;
# the lane switches x=52 (size) / 101 (lock) / 150 (eye) / 199 (mute) /
# 324 (more); the three visible rows at y=1453 / 1598 / 1743.
$clipMidX = 450; $clipMidY = 1750
$hdrSize = 52; $hdrMore = 324; $hdrY = 1743
# The timeline tab strip: "Timeline 1" at y≈1208, its "+" at x≈152.
$tabPlusX = 198; $tabY = 1213
# The media pane's first media card (the only one in this fixture).
$mediaCardX = 163; $mediaCardY = 300

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Shot 'r99-probe-open'
  Click $hdrMore $hdrY 900
  Shot 'r99-probe-more-menu'
  Click $hdrSize $hdrY 900
  Shot 'r99-probe-size-menu'
  Click 1440 1000 600
  Shot 'r99-probe-size-menu-closed'
  Click $tabPlusX $tabY 1200
  Shot 'r99-probe-tab-added'
  $saved = SavedProject
  $summary.Add("clips=" + @($saved.clips).Count + " tracks=" + @($saved.tracks).Count + " timelines=" + @($saved.timelines).Count)
  $summary.Add('late_open_done=' + (Stat $open 'late_open_done'))
}

elseif ($Mode -eq 'popups') {
  CleanStart
  $open = OpenProject
  # The size menu, alone: nothing else open to be dismissed by the tap.
  Click $hdrSize $hdrY 900
  Shot 'r99-popup-size'
  Click 1440 1000 600
  Click $hdrMore $hdrY 900
  Shot 'r99-popup-more'
  Click 1440 1000 600
  Click $tabPlusX $tabY 1500
  Shot 'r99-popup-tab-added'
  $saved = SavedProject
  $summary.Add("timelines=" + @($saved.timelines).Count + " tracks=" + @($saved.tracks).Count)
}
elseif ($Mode -eq 'tabs') {
  CleanStart
  $open = OpenProject
  $t0 = @((SavedProject).timelines).Count
  Click $tabPlusX $tabY 1500
  Shot 'r99-tabs-01-added'
  $s1 = SavedProject
  $t1 = @($s1.timelines).Count
  $summary.Add("timelines $t0->$t1")
  if ($t1 -ne ($t0 + 1)) { $summary.Add('FAIL the plus did not add a timeline') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

elseif ($Mode -eq 'size') {
  CleanStart
  $open = OpenProject
  Shot 'r99-size-01-auto'
  # The size menu's rows, from r99-popup-size.png: Auto 1762, Small 1802,
  # Medium 1845, Large 1892; the list spans x 0..210, so its text sits at x≈90.
  Click $hdrSize $hdrY 900
  Click 90 1802 1200
  Shot 'r99-size-02-small'
  Click $hdrSize $hdrY 900
  Click 90 1762 1200
  Shot 'r99-size-03-auto-again'
  $summary.Add('two shots at two row heights; the proof is the card top in each')
  if ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('DONE') }
}
elseif ($Mode -eq 'delete') {
  CleanStart
  $open = OpenProject
  $t0 = @((SavedProject).tracks).Count
  Click $hdrMore $hdrY 900
  # The Delete item, from r99-popup-more (probe run): x 85..336, y≈1778.
  Click 210 1778 1200
  Shot 'r99-delete-01-sheet'
  $summary.Add("tracks_before=$t0 (the confirm sheet is in the shot)")
}
elseif ($Mode -eq 'deleteok') {
  CleanStart
  $open = OpenProject
  $s0 = SavedProject
  $t0 = @($s0.tracks).Count; $c0 = @($s0.clips).Count
  Click $hdrMore $hdrY 900
  Click 210 1778 1200
  # The sheet's Delete button, from r99-delete-01-sheet.png: display (645,386)
  # at 2.6667 -> physical (1720, 1029).
  Click 1720 1029 1500
  Shot 'r99-delete-02-done'
  $s1 = SavedProject
  $t1 = @($s1.tracks).Count; $c1 = @($s1.clips).Count
  $summary.Add("tracks $t0->$t1 clips $c0->$c1")
  if ($t1 -ne ($t0 - 1)) { $summary.Add('FAIL the lane was not removed') }
  elseif ($c1 -ne ($c0 - 2)) { $summary.Add('FAIL its two clips were not removed with it') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'drop') {
  CleanStart
  $open = OpenProject
  $s0 = SavedProject
  $c0 = @($s0.clips).Count
  # The media pane's only card spans physical x 213..437, y 245..453.
  # Drag it onto the clip lane, well past the end of c5 (which ends at
  # x≈786), so the drop lands on empty lane and nothing merges.
  Swipe 300 320 900 1760 2000
  Shot 'r99-drop-01-after'
  $s1 = SavedProject
  $c1 = @($s1.clips).Count
  $starts = @($s1.clips | Sort-Object start | ForEach-Object { [math]::Round($_.start, 2) })
  $summary.Add("clips $c0->$c1 starts=$($starts -join ',')")
  if ($c1 -ne ($c0 + 1)) { $summary.Add('FAIL the drop did not place a clip') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'size2') {
  CleanStart
  $open = OpenProject
  Click $hdrSize $hdrY 900
  Click 90 1802 1200
  Shot 'r99-size2-01-small'
  # The row moved down with the lane: re-measure before touching the menu
  # again (icons at 1541 / 1687 / 1832 after the shrink).
  Click $hdrSize 1832 900
  Shot 'r99-size2-02-menu-again'
  Click 90 1851 1200
  Shot 'r99-size2-03-auto'
  $summary.Add('menu reopened shot; Auto row clicked at 1851')
}
elseif ($Mode -eq 'size3') {
  CleanStart
  $open = OpenProject
  Click $hdrSize $hdrY 900
  Click 90 1802 1200
  Shot 'r99-size3-01-small'
  # The list hangs from the button and, with the row shrunk, its items are
  # Auto 1760 / Small 1803 / Medium 1848 / Large 1892 (r99-size2-02).
  Click $hdrSize 1832 900
  Click 90 1760 1200
  Shot 'r99-size3-02-auto'
}
$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
