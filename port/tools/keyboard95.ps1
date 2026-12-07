param(
  [ValidateSet('probe', 'fade', 'volume')][string]$Mode = 'probe',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r95'
)

# r95: the sound line and the fade knobs on a clip that actually has sound.
#  probe : open the two-clip fixture (d6a.mp4 carries a 440 Hz tone) and take
#          a picture, so the band and the knob can be measured, not guessed.
#  fade  : the selected clip's fade-in knob dragged inward, saved; then the
#          fade-out knob dragged inward, saved. The numbers are read back
#          from the project's concat.json, not from the wedge on the screen.
#  volume: the official Audio inspector's Volume Level slider, tapped to
#          +14 dB; the saved linear gain must rise. The inline line at the
#          bottom is mouse-only - the system gesture bar owns that strip.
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
# The picker already has this folder (it survives bm clean; the app's copy
# does not). A new folder under Documents would need the file manager's own
# grant, so the r95 fixture rides in the existing r78proj one.
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r95au'
$Manifest = 'concat.json'
$Media = 'd6a.mp4'
$LogFile = Join-Path $OutDir "r95-$Mode.log"
$SummaryFile = Join-Path $OutDir "r95-$Mode-summary.txt"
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
  # velocity 40000 keeps the press from resting; `swipe` on this device
  # sends only down/up for short travel, `drag` does send moves.
  & $Hdc shell uitest uiInput drag $x1 $y1 $x2 $y2 40000 | Out-Null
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r95layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r95layout.json "$env:TEMP\r95layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r95layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r95layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r95layout.json "$env:TEMP\r95layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r95layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r95layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r95layout.json "$env:TEMP\r95layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r95layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc file recv $manifest "$env:TEMP\r95saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r95saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

# The first clip's card, measured on r95-probe-selected.png: lime outline
# x=358..574, y=1717..1893. The fade knobs ride the wedge's top edge at
# y≈1838 (centres x≈370 and x≈562); the volume line at unity sits at y≈1868,
# halfway down the 49-pixel sound band (band 1844..1890).
$clipLeft = 358; $clipRight = 574
$clipTop = 1717; $clipBottom = 1893
$knobLeft = 370; $knobRight = 562
$knobY = 1838
$volumeY = 1868

if ($Mode -eq 'probe') {
  CleanStart
  $open = OpenProject
  Shot 'r95-probe-open'
  # Select the first clip so the fade knobs are shown, and take a second
  # picture: this is the geometry the drags will use.
  Click 450 1775 900
  Shot 'r95-probe-selected'
  $saved = SavedProject
  $n = if ($saved) { @($saved.clips).Count } else { -1 }
  $hasAudio = if ($saved) { @($saved.media)[0].hasAudio } else { $null }
  $summary.Add("clips=$n media_hasAudio=$hasAudio late_open_done=" + (Stat $open 'late_open_done'))
  if ($n -ne 2) { $summary.Add("FAIL expected 2 clips, got $n") }
  elseif (-not $hasAudio) { $summary.Add('FAIL the fixture media did not keep hasAudio') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'fade') {
  CleanStart
  $open = OpenProject
  Click 450 1775 900
  Shot 'r95-fade-01-selected'
  $s0 = SavedProject
  $f0in = [double]@($s0.clips | Sort-Object start)[0].fadeIn
  $f0out = [double]@($s0.clips | Sort-Object start)[0].fadeOut

  # The fade-in knob sits on the leading corner; dragging it inward (right)
  # lengthens the fade. 70 physical px is about 1.9 s at this zoom.
  $p0 = Probe
  Swipe $knobLeft $knobY ($knobLeft + 70) $knobY 1200
  $p1 = Probe
  Shot 'r95-fade-02-in'
  $s1 = SavedProject
  $fin = [double]@($s1.clips | Sort-Object start)[0].fadeIn

  # Fade out: the knob is on the trailing corner; inward is left.
  Click 450 1775 900
  Swipe $knobRight $knobY ($knobRight - 70) $knobY 1200
  Shot 'r95-fade-03-out'
  $s2 = SavedProject
  $fout = [double]@($s2.clips | Sort-Object start)[0].fadeOut

  $summary.Add("fade0_in=$f0in fade0_out=$f0out")
  $summary.Add("after_in start=" + @($s1.clips | Sort-Object start)[0].start + " duration=" + @($s1.clips | Sort-Object start)[0].duration)
  $summary.Add("probe_fade_before=" + (Stat $p0 'fade_calls') + "/" + (Stat $p0 'fade_seconds') + " after=" + (Stat $p1 'fade_calls') + "/" + (Stat $p1 'fade_seconds'))
  $summary.Add("fade_in=$fin fade_out=$fout")
  if (-not $s1 -or -not $s2) { $summary.Add('FAIL a save did not come back') }
  elseif ($fin -le 0.5) { $summary.Add('FAIL the fade-in drag did not take') }
  elseif ($fout -le 0.5) { $summary.Add('FAIL the fade-out drag did not take') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}
elseif ($Mode -eq 'volume') {
  CleanStart
  $open = OpenProject
  Click 420 1775 900
  # The inline volume line sits in the system's bottom gesture bar: a drag
  # that starts there is taken by the shell, and a 40 px swipe-up went
  # straight home (r95-volume-02-up.png from the first run).  The official
  # Audio inspector has the same control as a Volume Level slider that is
  # well above that bar, so touch goes through it.  Mouse still drags the
  # line; see the r95 notes.
  Click 2579 111 900
  Shot 'r95-volume-01-prepared'
  $s0 = SavedProject
  $v0 = [double]@($s0.clips | Sort-Object start)[0].volume

  $p0 = Probe
  # 0 dB on the slider is x≈2685.  A tap at x=2769 lands near +14 dB and the
  # studio stores linear gain 5.01; any value over 1.5 proves the touch path.
  Click 2769 329 900
  $p1 = Probe
  Shot 'r95-volume-02-up'
  $s1 = SavedProject
  $v1 = [double]@($s1.clips | Sort-Object start)[0].volume

  $summary.Add("probe_volume_before=" + (Stat $p0 'volume_calls') + "/" + (Stat $p0 'volume_gain') + " after=" + (Stat $p1 'volume_calls') + "/" + (Stat $p1 'volume_gain'))
  $summary.Add("volume0=$v0 volume1=$v1")
  if (-not $s1) { $summary.Add('FAIL a save did not come back') }
  elseif ([Math]::Abs($v0 - 1.0) -gt 0.01) { $summary.Add('FAIL the fixture did not start at unity') }
  elseif ($v1 -lt 1.5) { $summary.Add('FAIL the inspector slider did not raise the gain') }
  elseif ($v1 -gt 20.0) { $summary.Add('FAIL the gain left its range') }
  elseif ((AppPid) -notmatch '^\d+') { $summary.Add('FAIL the process is gone') }
  else { $summary.Add('PASS') }
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
