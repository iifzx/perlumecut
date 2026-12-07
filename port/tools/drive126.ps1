param(
  [string]$Actions = '',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r126',
  [string]$Folder = 'r123rare',
  [switch]$Restart,
  [switch]$Open
)

# r126 driver: r125's runner + typing into Slint fields, layout dump, and
# project push that makes the target folder first.
# Actions:
#   click:x,y  click2:x,y  shot:name  wait:ms  log  gen:tag  save:tag
#   openwelcome  open  push:<local dir>  type:x,y,text  key:<code>
#   chord:<mod>,<code>  dump  words  panel
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Remote = "$ProjectRoot/$Folder"
$Picked = "$FilesDir/picked/$Folder"

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 700) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Chord([int]$modifier, [int]$code, [int]$wait = 1200) {
  $a = @('-K', '-d', [string]$modifier, '-i', '60', '-d', [string]$code, '-i', '60', '-u', [string]$code, '-i', '60', '-u', [string]$modifier, '-i', '60')
  & $Hdc shell uinput @a | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Key([int]$code, [int]$wait = 400) {
  & $Hdc shell uinput -K -d $code -i 60 -u $code | Out-Null
  Start-Sleep -Milliseconds $wait
}
function TypeInto([int]$x, [int]$y, [string]$text) {
  & $Hdc shell "uitest uiInput inputText $x $y '$text'" | Out-Null
  Start-Sleep -Milliseconds 800
}
function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}
function AppPid { return (& $Hdc shell "pidof $Bundle" | Out-String).Trim() }
function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
  Start-Sleep -Seconds 5
  if ((AppPid) -notmatch '^\d+') { throw 'the app would not start' }
}
function FinishedCount {
  # The app's own log file carries the plain line; hilog only holds the
  # uiProbe log_tail, where spaces arrive as underscores.
  $n = (& $Hdc shell "cat $FilesDir/app.concat.editor/logs/concat-*.log 2>/dev/null | grep -c 'captions   finished'" | Out-String).Trim()
  if ($n -match '^\d+') { return [int]$n }
  return 0
}
function Generate([string]$tag) {
  $before = FinishedCount
  $sw = [Diagnostics.Stopwatch]::StartNew()
  Click 462 911 400
  $after = $before
  for ($i = 0; $i -lt 160; $i++) {
    Start-Sleep -Milliseconds 1500
    if ((AppPid) -notmatch '^\d+') { throw 'the app died while captions ran' }
    $after = FinishedCount
    if ($after -gt $before) { break }
  }
  $sw.Stop()
  if ($after -le $before) { throw 'the caption run never finished' }
  Write-Output ("gen {0}: {1:N1} s" -f $tag, $sw.Elapsed.TotalSeconds)
}
function Save([string]$tag) {
  Chord 29 31 2500
  Start-Sleep -Seconds 2
  $local = Join-Path $OutDir "r126-$tag-saved.json"
  & $Hdc file recv "$Picked/concat.json" $local | Out-Null
  $j = Get-Content -LiteralPath $local -Raw -Encoding UTF8 | ConvertFrom-Json
  $t = $j.timelines[0]
  $text = @($t.clips | Where-Object { $_.kind -eq 'text' })
  Write-Output ("saved={0} clips={1} tracks={2} text={3}" -f $local, @($t.clips).Count, @($t.tracks).Count, $text.Count)
  foreach ($c in $text) {
    Write-Output ("  {0} track={1} {2:N2}+{3:N2} {4}" -f $c.id, $c.trackId, $c.start, $c.duration, ($c.text.content -replace "`n", ' '))
  }
}
function Log([int]$n = 26) {
  $lines = & $Hdc shell "hilog -x | grep -E 'captions:|transcribe:'" 2>&1
  $lines | Select-Object -Last $n | ForEach-Object { Write-Output $_ }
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
function DumpLayout([string]$tag, [string]$bundle = 'com.huawei.hmos.filemanager') {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r126layout.json -b $bundle" | Out-Null
  $local = Join-Path $OutDir "r126-$tag-layout.json"
  & $Hdc file recv /data/local/tmp/r126layout.json $local | Out-Null
  Write-Output "layout $local"
}
function ClickFile([string]$name) {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r126layout.json -b com.huawei.hmos.filemanager" | Out-Null
  & $Hdc file recv /data/local/tmp/r126layout.json "$env:TEMP\r126layout.json" | Out-Null
  $layout = Get-Content -LiteralPath "$env:TEMP\r126layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
    & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r126layout.json -b com.huawei.hmos.filemanager" | Out-Null
    & $Hdc file recv /data/local/tmp/r126layout.json "$env:TEMP\r126layout.json" | Out-Null
    $layout = Get-Content -LiteralPath "$env:TEMP\r126layout.json" -Raw -Encoding UTF8 | ConvertFrom-Json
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
function Push([string]$dir) {
  $local = [IO.Path]::GetFullPath($dir)
  & $Hdc shell "mkdir -p $Remote" | Out-Null
  $jobs = @()
  $manifest = Join-Path $local 'concat.json'
  if (Test-Path -LiteralPath $manifest) { $jobs += , @($manifest, 'concat.json') }
  foreach ($file in (Get-ChildItem -LiteralPath $local -File | Where-Object { $_.Extension -in '.wav', '.mp4', '.m4a' })) {
    $jobs += , @($file.FullName, $file.Name)
  }
  foreach ($job in $jobs) {
    Push-Location (Split-Path $job[0])
    & $Hdc file send (Split-Path $job[0] -Leaf) "$Remote/$($job[1])" | Out-Null
    Pop-Location
  }
  & $Hdc shell "rm -f $FilesDir/app.concat.editor/recents.json 2>/dev/null" | Out-Null
  Write-Output "pushed $local -> $Remote"
}
function OpenFromWelcome {
  Click 244 221 1800
  ClickFile $Folder
  ClickButton '选择' 300
  Start-Sleep -Seconds 6
  Write-Output "opened from welcome pid=$(AppPid)"
}
function OpenProject {
  $before = AppPid
  Chord 29 24 2500
  Start-Sleep -Seconds 2
  ClickFile $Folder
  ClickButton '选择' 300
  Start-Sleep -Seconds 6
  Write-Output "opened pid=$(AppPid)"
}

Write-Output "pid=$(AppPid)"
if ($Restart) {
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  StartApp
}
if ($Open) { OpenProject }

foreach ($action in ($Actions -split ';')) {
  $action = $action.Trim()
  if (-not $action) { continue }
  $parts = $action -split ':', 2
  $verb = $parts[0]
  $arg = if ($parts.Count -gt 1) { $parts[1] } else { '' }
  switch ($verb) {
    'click' { $xy = $arg -split ','; Click ([int]$xy[0]) ([int]$xy[1]) 800 }
    'click2' { $xy = $arg -split ','; Click ([int]$xy[0]) ([int]$xy[1]) 2000 }
    'shot' { Shot $arg }
    'wait' { Start-Sleep -Milliseconds ([int]$arg) }
    'log' { Log }
    'gen' { Generate $arg }
    'save' { Save $arg }
    'push' { Push $arg }
    'openwelcome' { OpenFromWelcome }
    'open' { OpenProject }
    'recents' { & $Hdc shell "rm -f $FilesDir/app.concat.editor/recents.json 2>/dev/null" | Out-Null }
    'type' { $p = $arg -split ',', 3; TypeInto -x ([int]$p[0]) -y ([int]$p[1]) -text $p[2] }
    'key' { Key ([int]$arg) }
    'chord' { $p = $arg -split ','; Chord ([int]$p[0]) ([int]$p[1]) 1200 }
    'dump' { DumpLayout $arg $Bundle }
    default { throw "unknown action: $action" }
  }
}
Write-Output "pidEnd=$(AppPid)"
