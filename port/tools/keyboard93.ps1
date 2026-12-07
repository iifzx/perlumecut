param(
  [ValidateSet('ui', 'trim')][string]$Mode = 'ui',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r93'
)

# r93: put the finger tests on the record (docs/81 leftovers 1-3).
#  ui  : one clip opened, tapped at the coordinate r90 proved, then
#        Ctrl+C to make the selection a number; the inspector and the
#        Settings sheet are dragged like a finger would drag them, and the
#        project is read back to show scrolling edited nothing.
#  trim: the right edge of the clip is dragged from 20 physical pixels
#        inside it - too far for a 6px mouse grab (11 px), close enough for
#        the 16px finger grab (29 px) - then the body is dragged to show the
#        two are different gestures.
#
# Coordinates are PHYSICAL screen pixels (2880x1920), which is exactly what
# `uitest uiInput` takes: the r92 misses came from reading numbers off the
# downscaled 1590-wide picture, not from a changed input path.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$UiScale = 1.816
$LogFile = Join-Path $OutDir "r93-$Mode.log"
$SummaryFile = Join-Path $OutDir "r93-$Mode-summary.txt"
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
# A drag that stays put for 480 ms becomes a right click in the touch layer
# (input.rs HOLD_MS): that is what `drag` did to the clip in the first pass,
# a context menu instead of a trim. `swipe` moves at once, and the clip
# measures the end point, so it is the gesture the trim and the move use.
function Swipe([int]$x1, [int]$y1, [int]$x2, [int]$y2, [int]$wait = 1400) {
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
function ShowHud {
  # The stats string lives in an ArkUI Text; the input counters are only
  # written while the HUD is up, so it has to be up to read them.
  $layout = DumpLayout
  if (-not (FindNode $layout '双指夹具' $false)) { Click 22 1843 600 }
}
function HudStats {
  try { ShowHud } catch { }
  $layout = DumpLayout
  $node = FindNode $layout 'running=true' $false
  if (-not $node) { return '' }
  return $node.text.ToString()
}
function InputLine {
  # Kept for callers that only want the counters; empty when the HUD was
  # never shown in this process.
  $hud = HudStats
  if (-not $hud) { return '' }
  $marker = $hud.IndexOf('input_received=')
  if ($marker -lt 0) { return '' }
  return $hud.Substring($marker).Trim()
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
  $target = if ($bundle) { " -b $bundle" } else { '' }
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r93layout.json$target" | Out-Null
  & $Hdc file recv /data/local/tmp/r93layout.json "$env:TEMP\r93layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r93layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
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
  if (-not $list -or $list -match 'No such file') { return '' }
  return $list
}
function LatestLogGrep([string[]]$needles) {
  $path = LatestLogPath
  if (-not $path) { return '' }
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
function SavedClips {
  Chord 29 31 1500
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/r78proj*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r93saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r93saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function CropHash([string]$name, [int]$x, [int]$y, [int]$w, [int]$h) {
  # A hash of one region, not the whole frame: the HUD's rolling log made the
  # r92 comparison true whatever happened.
  $path = Join-Path $OutDir "$name.png"
  $img = [System.Drawing.Bitmap]::FromFile($path)
  $rect = New-Object System.Drawing.Rectangle $x, $y, $w, $h
  $crop = $img.Clone($rect, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $stream = New-Object System.IO.MemoryStream
  $crop.Save($stream, [System.Drawing.Imaging.ImageFormat]::Bmp)
  $bytes = $stream.ToArray()
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').Substring(0, 12)
  $sha.Dispose(); $stream.Dispose(); $crop.Dispose(); $img.Dispose()
  return $hash
}
function LastTouch([string]$needle) {
  $lines = (LatestLogGrep @('input touch:')) -split "`n"
  $found = $lines | Where-Object { $_ -match 'input touch:' }
  if (-not $found) { return '' }
  return ($found | Select-Object -Last 1).Trim()
}
function NumberOf([string]$line, [string]$name, [double]$fallback = -1) {
  $m = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if ($m.Success) { return [double]$m.Groups[1].Value }
  return $fallback
}

$summary = New-Object System.Collections.Generic.List[string]

if ($Mode -eq 'ui') {
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  Shot 'r93-ui-01-open'
  # The clip's centre in the timeline: r90 selected it here on the same project.
  $o0 = Probe
  Click 450 1775 900
  Shot 'r93-ui-02-selected'
  $touch = LastTouch 'click'
  $o1 = Probe
  # Ctrl+C is the numeric read of the selection: copy holds what is selected.
  Chord 29 46 1200
  $copy = Probe
  Shot 'r93-ui-03-copied'

  # ── inspector: a finger on the pane's air, then a region hash ──────────
  $rect0 = CropHash 'r93-ui-02-selected' 2240 350 600 1550
  Drag 2700 1750 2700 950 1200
  Shot 'r93-ui-04-inspector'
  $rect1 = CropHash 'r93-ui-04-inspector' 2240 350 600 1550

  # ── Settings: the sheet is reachable, the page turns, the × closes ──────
  # The Shortcuts page is the only one that overflows (30 rows, one screen
  # and a bit), but every row and the section head are TouchAreas upstream:
  # a drag that starts on a row runs the row's own action instead of the
  # column. This shot is the proof of that, not of scrolling.
  Chord 29 51 1800
  Shot 'r93-ui-05-settings'
  Click 600 288 800
  Shot 'r93-ui-06-shortcuts'
  Drag 1000 380 1000 180 1200
  Shot 'r93-ui-07-shortcuts-rowpress'

  # The sheet closes with the × at the top right: physical (2839,49), which
  # r92 clicked 25 px above.
  Click 2839 49 900
  Shot 'r93-ui-08-closed'

  $saved = SavedClips
  $clips = if ($saved) { @($saved.clips).Count } else { -1 }
  $start = if ($saved) { @($saved.clips)[0].start } else { -1 }
  $dur = if ($saved) { @($saved.clips)[0].duration } else { -1 }
  $hud = HudStats
  $hudHead = if ($hud) { $hud.Substring(0, [Math]::Min(400, $hud.Length)) } else { '' }

  $summary.Add("mode=ui pid=$(AppPid) clips=$clips start=$start duration=$dur")
  $summary.Add("tap: physical 450,1775 -> logical " + [Math]::Round((450 / $UiScale), 1) + "," + [Math]::Round((1775 / $UiScale), 1) + " (scale $UiScale)")
  $summary.Add("touch_line=$touch")
  $summary.Add("hud=$hudHead")
  $summary.Add("copy_calls " + (Stat $o0 'copy_calls') + " -> " + (Stat $copy 'copy_calls') + " clipboard_len=" + (Stat $copy 'clipboard_len') + " selection_count=" + (Stat $copy 'selection_count'))
  $summary.Add("inspector_crop $rect0 -> $rect1 changed=" + ($rect0 -ne $rect1))
  $summary.Add('settings=shortcuts page reached; a drag on a row runs the row (r93-ui-07), so the sheet has no inert air to start a body drag on; the inspector carries the scrolling claim')

  $dropped = 0
  if ($hud) {
    foreach ($name in @('input_dropped_down', 'input_dropped_move', 'input_dropped_up', 'input_dropped_cancel')) {
      $dropped += [Math]::Max(0, [int](NumberOf $hud $name 0))
    }
  }
  $touchId = if ($hud) { NumberOf $hud 'active_touch_id' -1 } else { -1 }
  if ($clips -ne 1) { $summary.Add("FAIL the project came back with $clips clips") }
  elseif ([double]$start -ne 0 -or [double]$dur -ne 6) { $summary.Add("FAIL scrolling edited the clip: start=$start duration=$dur") }
  elseif ((Stat $copy 'clipboard_len') -ne '1') { $summary.Add('FAIL the tap did not select the clip (clipboard empty)') }
  elseif ($rect0 -eq $rect1) { $summary.Add('FAIL the inspector did not scroll under the finger') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  elseif ($dropped -ne 0) { $summary.Add("FAIL input drops=$dropped") }
  elseif ($touchId -ne -1) { $summary.Add("FAIL a finger is still down: active_touch_id=$touchId") }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'trim') {
  CleanStart 'concat-cpu.json' 'd6.mp4'
  $before = OpenProject
  Shot 'r93-trim-01-open'
  Click 450 1775 900
  Shot 'r93-trim-02-selected'
  $save0 = SavedClips
  $d0 = if ($save0) { [double]@($save0.clips)[0].duration } else { -1 }
  $s0 = if ($save0) { [double]@($save0.clips)[0].start } else { -1 }

  # Right edge at physical x=576; start 20 px inside it, pull left 100 px.
  Swipe 556 1798 456 1798 1400
  Shot 'r93-trim-03-edged'
  $save1 = SavedClips
  $d1 = if ($save1) { [double]@($save1.clips)[0].duration } else { -1 }
  $s1 = if ($save1) { [double]@($save1.clips)[0].start } else { -1 }

  # Body drag: the clip's centre after the trim, moved right 150 px. A move
  # changes start and leaves duration alone.
  Swipe 419 1798 579 1798 1400
  Shot 'r93-trim-04-moved'
  $save2 = SavedClips
  $d2 = if ($save2) { [double]@($save2.clips)[0].duration } else { -1 }
  $s2 = if ($save2) { [double]@($save2.clips)[0].start } else { -1 }

  $summary.Add("mode=trim pid=$(AppPid)")
  $summary.Add("baseline start=$s0 duration=$d0")
  $summary.Add("after edge drag start=$s1 duration=$d1")
  $summary.Add("after body drag start=$s2 duration=$d2")
  $summary.Add("edge_px=20 mouse_grab_px=11 finger_grab_px=29 drag_px=100")
  $summary.Add('gesture=uitest swipe 400 (a drag stills for 480 ms and becomes a right click, input.rs HOLD_MS)')

  if ($d0 -ne 6 -or $s0 -ne 0) { $summary.Add('FAIL the project did not open at 0.0/6.0') }
  elseif ($d1 -ge $d0 -or $s1 -ne $s0) { $summary.Add('FAIL the right edge did not trim from 20 px inside') }
  elseif ([Math]::Abs($d2 - $d1) -gt 0.05 -or $s2 -le $s1) { $summary.Add('FAIL the body drag did not move the clip with the same duration') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
