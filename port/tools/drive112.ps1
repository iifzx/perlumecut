param(
  [string]$Actions = '',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r112',
  [switch]$Open,
  [string]$Tag = 'x'
)

# r112 driver: r108's action runner without the trailing canvas click.
# Actions: click:x,y  swipe:x1,y1,x2,y2[,ms]  shot:name  probe  dump  wait:ms
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 600) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Swipe([int]$x1, [int]$y1, [int]$x2, [int]$y2, [int]$ms = 400, [int]$wait = 900) {
  & $Hdc shell uitest uiInput swipe $x1 $y1 $x2 $y2 $ms | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Chord([int]$modifier, [int]$code, [int]$wait = 1000) {
  $a = @('-K', '-d', [string]$modifier, '-i', '60', '-d', [string]$code, '-i', '60', '-u', [string]$code, '-i', '60', '-u', [string]$modifier, '-i', '60')
  & $Hdc shell uinput @a | Out-Null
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
  Start-Sleep -Seconds 5
  # r112: no trailing canvas click - the middle pane may be the keyframe graph.
}
function Probe {
  for ($attempt = 0; $attempt -lt 10; $attempt++) {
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
function FindNode($node, [string]$text) {
  if ($node.attributes) {
    $attrs = $node.attributes
    $shown = (-not ($attrs.PSObject.Properties.Name -contains 'visible')) -or ($attrs.visible -eq 'true')
    if ($shown -and $attrs.text -and $attrs.text.ToString() -eq $text) { return $attrs }
  }
  foreach ($child in $node.children) {
    $found = FindNode $child $text
    if ($found) { return $found }
  }
  return $null
}
function ClickFile([string]$name) {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r108layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r108layout.json "$env:TEMP\r108layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r108layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
  $node = FindNode $layout $name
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
function ClickButton($text, [int]$wait = 800) {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r108layout.json -b com.huawei.hmos.filemanager" | Out-Null
    & $Hdc file recv /data/local/tmp/r108layout.json "$env:TEMP\r108layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r108layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    $attrs = FindNode $layout $text
    if ($attrs) {
      $m = [regex]::Match($attrs.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
      if ($m.Success) {
        Click ([int]((([int]$m.Groups[1].Value) + ([int]$m.Groups[3].Value)) / 2)) ([int]((([int]$m.Groups[2].Value) + ([int]$m.Groups[4].Value)) / 2)) $wait
        return
      }
    }
    Start-Sleep -Milliseconds 600
  }
  throw "button not found: $text"
}
function OpenProject {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O did not fire once' }
  Start-Sleep -Seconds 2
  ClickFile 'r78proj'
  ClickButton '选择' 200
  for ($i = 0; $i -lt 40; $i++) {
    if ((AppPid) -notmatch '^\d+') { throw 'the app died during import' }
    $imp = Probe
    if ([int64](Stat $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ([int64](Stat $imp 'late_open_done') -lt 1) { throw 'the project did not open' }
  Write-Output "open late_open_done=$(Stat $imp 'late_open_done')"
}
function Dump {
  $manifest = (& $Hdc shell "ls -1t $FilesDir/picked/*/concat.json 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $manifest -or $manifest -match 'No such file') { throw 'no saved project json on device' }
  $local = Join-Path $OutDir "r108-$Tag-saved.json"
  & $Hdc file recv $manifest $local | Out-Null
  $j = Get-Content -LiteralPath $local -Raw -Encoding UTF8 | ConvertFrom-Json
  foreach ($clip in $j.clips) {
    $fx = @($clip.videoEffects) -join ','
    $names = (@($clip.videoEffects) | ForEach-Object { $_.id }) -join ','
    Write-Output "clip=$($clip.id) kind=$($clip.kind) opacity=$($clip.opacity) start=$($clip.start) effects=$names keys=$(@($clip.keys).Count)"
    foreach ($e in @($clip.videoEffects)) {
      if ($e.params) {
        $pairs = ($e.params.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '; '
        Write-Output "  $($e.id) params: $pairs"
      }
    }
  }
}

Write-Output "pid=$(AppPid)"
StartApp
if ($Open) { OpenProject }

foreach ($action in ($Actions -split ';')) {
  $action = $action.Trim()
  if (-not $action) { continue }
  $parts = $action -split ':', 2
  $verb = $parts[0]
  $arg = if ($parts.Count -gt 1) { $parts[1] } else { '' }
  switch ($verb) {
    'click' { $xy = $arg -split ','; Click ([int]$xy[0]) ([int]$xy[1]) 800 }
    'dclick' { $xy = $arg -split ','; & $Hdc shell uitest uiInput doubleClick ([int]$xy[0]) ([int]$xy[1]) | Out-Null; Start-Sleep -Milliseconds 1400 }
    'dtap' { $xy = $arg -split ','; & $Hdc shell uitest uiInput click ([int]$xy[0]) ([int]$xy[1]) | Out-Null; Start-Sleep -Milliseconds 90; & $Hdc shell uitest uiInput click ([int]$xy[0]) ([int]$xy[1]) | Out-Null; Start-Sleep -Milliseconds 1400 }
    'dtap2' { $xy = $arg -split ','; & $Hdc shell "uitest uiInput click $([int]$xy[0]) $([int]$xy[1]); uitest uiInput click $([int]$xy[0]) $([int]$xy[1])" | Out-Null; Start-Sleep -Milliseconds 1600 }
    'swipe' {
      $n = $arg -split ','
      $ms = if ($n.Count -ge 5) { [int]$n[4] } else { 400 }
      Swipe ([int]$n[0]) ([int]$n[1]) ([int]$n[2]) ([int]$n[3]) $ms 900
    }
    'longpress' { $xy = $arg -split ','; & $Hdc shell uitest uiInput drag ([int]$xy[0]) ([int]$xy[1]) ([int]$xy[0]) ([int]$xy[1]) 1200 | Out-Null; Start-Sleep -Milliseconds 900 }
    'shot' { Shot $arg }
    'wait' { Start-Sleep -Milliseconds ([int]$arg) }
    'probe' { Write-Output (Probe) }
    'dump' { Dump }
    'ctrl-s' { Chord 29 31 2500 }
    'ctrl-o' { Chord 29 24 2500 }
    default { throw "unknown action: $action" }
  }
}
Write-Output "pidEnd=$(AppPid)"
