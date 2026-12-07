param(
  [ValidateSet('cut')][string]$Mode = 'cut',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r105'
)

# r105: the transition panel's leftovers. The r104 report dragged the ramp
# from the head of its row rather than from the number field, and clicked a
# library filter card once (which only auditions it). This round starts every
# drag inside the value field, lays a filter as a layer clip, and gives the
# transition a real cut to sit on: the fixture's c4 now ends at 8 s, where
# c5 begins.
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r105cut'
$Manifest = 'concat.json'
$Media = 'd6a.mp4'
$LogFile = Join-Path $OutDir "r105-$Mode.log"
$SummaryFile = Join-Path $OutDir "r105-$Mode-summary.txt"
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r105layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r105layout.json "$env:TEMP\r105layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r105layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r105layout.json$target" | Out-Null
    & $Hdc file recv /data/local/tmp/r105layout.json "$env:TEMP\r105layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r105layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  & $Hdc shell "mkdir -p $Remote" | Out-Null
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
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r105layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r105layout.json "$env:TEMP\r105layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r105layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/$Folder*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { return $null }
  & $Hdc file recv $manifest "$env:TEMP\r105saved.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r105saved.json" -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Save {
  Chord 29 31 1000
  Start-Sleep -Seconds 2
}

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("mode=$Mode pid=$(AppPid)")

if ($Mode -eq 'cut') {
  CleanStart
  OpenProject | Out-Null
  Shot 'r105-cut-00-open'
  # c4 now ends at 8 s, where c5 begins: one click on c5 names the cut, and
  # apply_transition centres the new clip on it.
  Click 770 1750 900
  Click 552 120 1200
  Shot 'r105-cut-01-page'
  Click 347 387 1600
  Shot 'r105-cut-02-laid'
  Save
  $s = SavedProject
  $tr = @($s.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })
  $summary.Add("transitions=" + @($tr).Count)
  if (@($tr).Count -gt 0) {
    $t = $tr[0]
    $summary.Add("start=$($t.start) duration=$($t.duration) track=$($t.trackId) opacity=$($t.opacity)")
    $summary.Add("fadeIn=$($t.fadeIn) fadeOut=$($t.fadeOut)")
  }
  # Ramp in / Ramp out: the same Param rows at y 485 and 567. Drag from inside
  # the number field (x 2765), not from the head of the row.
  Swipe 2750 484 2835 484 900
  Shot 'r105-cut-03-rampin'
  Swipe 2750 567 2835 567 900
  Shot 'r105-cut-04-rampout'
  Save
  $s2 = SavedProject
  $tr2 = @($s2.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })[0]
  $summary.Add("afterRamp fadeIn=$($tr2.fadeIn) fadeOut=$($tr2.fadeOut)")
  Click 2533 195 900
  Shot 'r105-cut-05-adjust'
  Click 2739 195 900
  Shot 'r105-cut-06-effects'
  if (@($tr2.videoEffects).Count -gt 0) {
    # The effect row's switch sits at the very left of the row.
    Click 2285 340 900
    Save
    $s3 = SavedProject
    $tr3 = @($s3.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })[0]
    $summary.Add("effectOff=" + ($tr3.videoEffects | ConvertTo-Json -Compress -Depth 4))
    Click 2285 340 900
    Save
    $s4 = SavedProject
    $tr4 = @($s4.timelines[0].clips | Where-Object { $_.kind -eq 'transition' })[0]
    $summary.Add("effectOn=" + ($tr4.videoEffects | ConvertTo-Json -Compress -Depth 4))
  }
  $summary.Add("pidEnd=$(AppPid)")
}

$summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
$summary | ForEach-Object { Write-Output $_ }
Stop-Transcript | Out-Null
