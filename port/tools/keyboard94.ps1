param(
  [ValidateSet('probe', 'band', 'snap', 'undo')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r94'
)

# r94: selection and snapping on two clips.
#  probe: open the two-clip fixture and take a picture, so the clip boxes
#         can be measured instead of guessed.
#  band : a marquee dragged over both clips; the selection is read back as
#         two clips in the clipboard, not as a color on the screen.
#  snap : the second clip dragged to within a few pixels of the first one's
#         end; the saved start must be exactly 6.0, not 5.8 or 6.1.
#
# Coordinates are PHYSICAL pixels (2880x1920); `uitest uiInput` takes them
# that way (docs/02 section 7).
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r94two'
$Manifest = 'concat-cpu.json'
$Media = 'd6.mp4'
$LogFile = Join-Path $OutDir "r94-$Mode.log"
$SummaryFile = Join-Path $OutDir "r94-$Mode-summary.txt"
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
function ClickRow([string]$text) {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r94layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r94layout.json "$env:TEMP\r94layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r94layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r94layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r94layout.json "$env:TEMP\r94layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r94layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r94layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r94layout.json "$env:TEMP\r94layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r94layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r94saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r94saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Shot 'r94-probe-open'
  $saved = SavedProject
  $n = if ($saved) { @($saved.clips).Count } else { -1 }
  $summary.Add("clips=$n late_open_done=" + (Stat $open 'late_open_done'))
  if ($n -ne 2) { $summary.Add("FAIL expected 2 clips, got $n") } else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'band') {
  CleanStart
  $open = OpenProject
  Shot 'r94-band-01-open'
  $p0 = Probe
  # The marquee: start on empty lane left of the first clip, sweep down-right
  # past both of them. X/Y are filled in from the probe picture.
  $x0 = 358; $y0 = 1500; $x1 = 900; $y1 = 1900
  Swipe $x0 $y0 $x1 $y1 1400
  Shot 'r94-band-02-banded'
  $p1 = Probe
  Chord 29 46 1200
  $p2 = Probe
  Shot 'r94-band-03-copied'
  $saved = SavedProject
  $summary.Add("band $x0,$y0 -> $x1,$y1")
  $summary.Add("selection_before=" + (Stat $p0 'selection_count') + " selection_after=" + (Stat $p1 'selection_count') + " clipboard_len=" + (Stat $p2 'clipboard_len'))
  # selection_count is only written when a shortcut fires (keyboard.rs), so it reads stale after a pure drag; the clipboard is the real read of the band.
  if ((StatInt $p2 'clipboard_len') -lt 2) { $summary.Add('FAIL the copy of the band held ' + (Stat $p2 'clipboard_len') + ' clip(s)') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'undo') {
  CleanStart
  $open = OpenProject
  $s0 = SavedProject
  # One move: the second clip onto the first one's end (6.0), then the
  # tray's two arrows. Undo has to put 8.0 back; redo has to take 6.0 again.
  Swipe 757 1820 689 1820 1400
  $s1 = SavedProject
  Chord 29 44 1200
  Shot 'r94-undo-01'
  $s2 = SavedProject
  Chord 29 21 1200
  Shot 'r94-undo-02-redo'
  $s3 = SavedProject
  $starts = {
    param($doc)
    if (-not $doc) { return '' }
    (@($doc.clips | Sort-Object start) | ForEach-Object { $_.start }) -join ','
  }
  $summary.Add("starts 0=" + (& $starts $s0) + " moved=" + (& $starts $s1) + " undo=" + (& $starts $s2) + " redo=" + (& $starts $s3))
  if (-not $s1 -or -not $s2 -or -not $s3) { $summary.Add('FAIL a save did not come back') }
  elseif ([Math]::Abs([double]@($s1.clips | Sort-Object start)[1].start - 6.0) -gt 0.01) { $summary.Add('FAIL the move did not happen') }
  elseif ([Math]::Abs([double]@($s2.clips | Sort-Object start)[1].start - 8.0) -gt 0.01) { $summary.Add('FAIL undo did not restore 8.0') }
  elseif ([Math]::Abs([double]@($s3.clips | Sort-Object start)[1].start - 6.0) -gt 0.01) { $summary.Add('FAIL redo did not put 6.0 back') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'snap') {
  CleanStart
  $open = OpenProject
  Shot 'r94-snap-01-open'
  $s0 = SavedProject
  $before = @($s0.clips | Sort-Object start)
  $aEnd = [double]$before[0].start + [double]$before[0].duration

  # 1) the second clip dragged to within a few pixels of the first one's
  #    end: the landing point is what snapping decides.
  $x0 = 757; $y0 = 1820; $x1 = 689; $y1 = 1820
  Swipe $x0 $y0 $x1 $y1 1400
  Shot 'r94-snap-02-dragged'
  $s1 = SavedProject
  $after = @($s1.clips | Sort-Object start)
  $near1 = $after | Sort-Object { [Math]::Abs([double]$_.start - $aEnd) } | Select-Object -First 1

  # 2) control: the same clip pulled away from any edge. If the first
  #    landing was only a coincidence of drag distance, free placement
  #    would still land on a round number here.
  Swipe 688 1820 746 1820 1400
  Shot 'r94-snap-03-control'
  $s2 = SavedProject
  $after2 = @($s2.clips | Sort-Object start)
  $near2 = $after2 | Sort-Object { [Math]::Abs([double]$_.start - $aEnd) } | Select-Object -First 1

  # 3) and back toward the edge: only a live snap puts it on 6.0 again.
  Swipe 746 1820 700 1820 1400
  Shot 'r94-snap-04-again'
  $s3 = SavedProject
  $after3 = @($s3.clips | Sort-Object start)
  $near3 = $after3 | Sort-Object { [Math]::Abs([double]$_.start - $aEnd) } | Select-Object -First 1

  $summary.Add("clip_end=$aEnd drag $x0,$y0 -> $x1,$y1")
  $summary.Add("starts_before=" + (($before | ForEach-Object { $_.start }) -join ',') + " starts_after_1=" + (($after | ForEach-Object { $_.start }) -join ','))
  $summary.Add("snap1 nearest=" + $near1.start + " distance=" + [Math]::Round([Math]::Abs([double]$near1.start - $aEnd), 4))
  $summary.Add("control starts=" + (($after2 | ForEach-Object { $_.start }) -join ',') + " nearest=" + $near2.start + " distance=" + [Math]::Round([Math]::Abs([double]$near2.start - $aEnd), 4))
  $summary.Add("snap2 nearest=" + $near3.start + " distance=" + [Math]::Round([Math]::Abs([double]$near3.start - $aEnd), 4))
  if (-not $s1 -or -not $s2 -or -not $s3) { $summary.Add('FAIL a save did not come back') }
  elseif ([Math]::Abs([double]$near1.start - $aEnd) -gt 0.001) { $summary.Add('FAIL the clip did not land on the edge') }
  elseif ([Math]::Abs([double]$near2.start - $aEnd) -lt 0.5) { $summary.Add('FAIL the control drag never left the edge') }
  elseif ([Math]::Abs([double]$near3.start - $aEnd) -gt 0.001) { $summary.Add('FAIL the second approach did not snap back') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
