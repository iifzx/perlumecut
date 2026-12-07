param(
  [ValidateSet('probe', 'header', 'linkage', 'meters')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r96'
)

# r96: the lane switches (mute / visibility / lock). The first two write the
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
$LogFile = Join-Path $OutDir "r96-$Mode.log"
$SummaryFile = Join-Path $OutDir "r96-$Mode-summary.txt"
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
  # long-press menu (r96-header-03 kept the menu open). `swipe` at 400 moves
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r96layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r96layout.json "$env:TEMP\r96layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r96layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r96layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r96layout.json "$env:TEMP\r96layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r96layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r96layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r96layout.json "$env:TEMP\r96layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r96layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r96saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r96saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function SavedText {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r96saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r96saved.json" -Raw -Encoding UTF8)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

# Measured on r95-probe-selected.png: first clip card x=358..574, y=1717..1893.
$clipLeft = 358; $clipRight = 574
$clipTop = 1717; $clipBottom = 1893
$clipMidX = 450; $clipMidY = 1775

# The lane switches, measured off r96-probe-open.png: icon centres x=52
# (size), 101 (lock), 150 (eye), 199 (mute), 324 (more); the three visible
# rows have their icon centres at y=1453, 1598, 1743. The clips sit on the
# bottom visible row, so its switches are the ones that touch them.
$hdrSize = 52; $hdrLock = 101; $hdrEye = 150; $hdrMute = 199
$hdrY = 1743

# The tray's switches, likewise measured: the green chain (linkage) at
# x=985, the meter button at x=2185, both on the control row at y=1269.
$linkX = 985; $linkY = 1269
$meterX = 2185; $meterY = 1269

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Shot 'r96-probe-open'
  Click $clipMidX $clipMidY 900
  Shot 'r96-probe-selected'
  $saved = SavedProject
  $tracks = @($saved.tracks)
  $summary.Add("clips=" + @($saved.clips).Count + " tracks=$($tracks.Count) T1muted=$($tracks[0].muted) T1visible=$($tracks[0].visible)")
  $summary.Add("late_open_done=" + (Stat $open 'late_open_done'))
  if (@($saved.clips).Count -ne 2) { $summary.Add('FAIL expected 2 clips') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'header') {
  CleanStart
  $open = OpenProject
  Click $clipMidX $clipMidY 900
  $s0 = SavedProject
  $before = @($s0.tracks)

  # Mute: the third switch on the clip row.
  Click $hdrMute $hdrY 900
  Shot 'r96-header-01-muted'
  $s1 = SavedProject
  $mutedIds = @(@($s1.tracks) | Where-Object { $_.muted } | ForEach-Object { $_.id })

  # Lock: the first switch after the size menu. Then drag the clip 68 px.
  Click $hdrLock $hdrY 900
  Shot 'r96-header-02-locked'
  $s3 = SavedProject
  $startLocked0 = [double]@($s3.clips | Sort-Object start)[0].start
  Drag $clipMidX $clipMidY ($clipMidX + 68) $clipMidY 1200
  $s4 = SavedProject
  $startLocked1 = [double]@($s4.clips | Sort-Object start)[0].start

  # Unlock and drag again: this one must move.
  Click $hdrLock $hdrY 900
  Drag $clipMidX $clipMidY ($clipMidX + 68) $clipMidY 1200
  Shot 'r96-header-03-unlocked-moved'
  $s5 = SavedProject
  $startFree = [double]@($s5.clips | Sort-Object start)[0].start

  # Visibility last: hiding a lane may collapse its row, which would move
  # every control below it, so nothing is clicked after this. A press on the
  # empty lane first closes anything the drags left open.
  Click 900 1600 600
  Click $hdrEye $hdrY 900
  Shot 'r96-header-04-hidden'
  $s2 = SavedProject
  $hiddenIds = @(@($s2.tracks) | Where-Object { -not $_.visible } | ForEach-Object { $_.id })

  $summary.Add("muted_ids=$($mutedIds -join ',') hidden_ids=$($hiddenIds -join ',')")
  $summary.Add("locked_drag=$startLocked0->$startLocked1 free_drag->$startFree")
  if ($mutedIds.Count -lt 1) { $summary.Add('FAIL the mute switch did not write the track') }
  elseif ($hiddenIds.Count -lt 1) { $summary.Add('FAIL the eye switch did not hide the track') }
  elseif ([Math]::Abs($startLocked1 - $startLocked0) -gt 0.01) { $summary.Add('FAIL a locked lane still moved its clip') }
  elseif ($startFree -le ($startLocked1 + 0.5)) { $summary.Add('FAIL the unlocked drag did not move') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'linkage') {
  CleanStart
  $open = OpenProject
  $t0 = SavedText
  $before = $t0 -match '"linkage"\s*:\s*false'

  # The tray's link switch: green chain, measured at x=985 y=1269.
  Click $linkX $linkY 900
  Shot 'r96-linkage-01-off'
  $t1 = SavedText
  $off = $t1 -match '"linkage"\s*:\s*false'

  Click $linkX $linkY 900
  Shot 'r96-linkage-02-on'
  $t2 = SavedText
  $on = -not ($t2 -match '"linkage"\s*:\s*false')

  $summary.Add("linkage_before_off=$before after_off=$off after_on=$on")
  if ($before) { $summary.Add('FAIL the fixture already had linkage off') }
  elseif (-not $off) { $summary.Add('FAIL the tray switch did not write linkage:false') }
  elseif (-not $on) { $summary.Add('FAIL switching back did not drop the key') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'meters') {
  CleanStart
  $open = OpenProject
  Shot 'r96-meters-01-on'
  Click $meterX $meterY 900
  Shot 'r96-meters-02-off'
  Click $meterX $meterY 900
  Shot 'r96-meters-03-on-again'
  $summary.Add('shots taken; the pixel proof is in r96-meters-*.png')
  if ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('DONE') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
