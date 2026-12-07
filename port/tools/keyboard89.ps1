param(
  [ValidateSet('4k', '4k1080', '12x4k', 'hdr4k', 'hdr1080', 'soak4k', 'startup')][string]$Mode = '4k',
  [int]$Runs = 8,
  [int]$Wait = 20,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r89'
)

# r89：GL 唯一设备腿（docs/79）+ 4K/HDR 素材走官方 UI。
#  4k / 4k1080 / hdr4k / hdr1080：清数据 → 导入 → 预览 → 导出 → 校验 mp4
#  soak4k：每轮清数据 + 导入 4K 工程，只验启动/导入/预览三条开设备路径
#  startup：转 startup89.ps1
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$ProjectRoot = '/storage/media/100/local/files/Docs/Documents'
$Folder = 'r78proj'
$Remote = "$ProjectRoot/$Folder"
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$LogFile = Join-Path $OutDir "r89-$Mode.log"
$SummaryFile = Join-Path $OutDir "r89-$Mode-summary.txt"
Start-Transcript -Path $LogFile -Force | Out-Null

$Scenarios = @{
  '4k' = @{ Manifest = 'concat-4k.json'; Media = 'bench-4k-h264.mp4'; Width = 3840; Height = 2160; Duration = 10.0 }
  '4k1080' = @{ Manifest = 'concat-4k1080.json'; Media = 'bench-4k-h264.mp4'; Width = 1920; Height = 1080; Duration = 10.0 }
  '12x4k' = @{ Manifest = 'concat-12x4k.json'; Media = 'bench-4k-h264.mp4'; Width = 1920; Height = 1080; Duration = 120.0 }
  'hdr4k' = @{ Manifest = 'concat-hdr4k.json'; Media = 'bench-4k-hdr10.mp4'; Width = 3840; Height = 2160; Duration = 10.0 }
  'hdr1080' = @{ Manifest = 'concat-hdr1080.json'; Media = 'hdr10-audio-20s.mp4'; Width = 1920; Height = 1080; Duration = 20.0 }
}

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function DoubleClick([int]$x, [int]$y, [int]$wait = 1200) {
  & $Hdc shell uitest uiInput doubleClick $x $y | Out-Null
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
function DumpLayout {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r89layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r89layout.json "$env:TEMP\r89layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r89layout.json" -Raw | ConvertFrom-Json)
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800) {
  $layout = DumpLayout
  foreach ($text in $texts) {
    $attrs = FindNodeExact $layout $text
    if (-not $attrs) { $attrs = FindNode $layout $text $false }
    if ($attrs) {
      $point = BoundsCenter $attrs.bounds
      if ($point) {
        Click $point[0] $point[1] $wait
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
}
function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
  if (-not $attrs) { throw "row not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "row bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 700
}
function PushMedia([string]$media) {
  $probe = (& $Hdc shell "ls $Remote/$media 2>/dev/null" | Out-String).Trim()
  if ($probe -and $probe -notmatch 'No such file') { return }
  & $Hdc file send "$Local\$media" "$Remote/$media" | Out-Null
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
    PushMedia $media
  }
  StartApp
}
function OpenProject {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  $layout = DumpLayout
  if (-not (FindNode $layout $Folder $false)) {
    DoubleClick 584 579 1200
    Start-Sleep -Milliseconds 800
    $layout = DumpLayout
  }
  ClickRow $Folder
  ClickButtonAny @('选择', 'Select') 200
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 40; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  if ((StatInt $imp 'late_open_done') -lt 1) { throw 'the project did not open' }
  return $imp
}
function LatestLogPath {
  $list = (& $Hdc shell "ls -1t $FilesDir/app.concat.editor/logs/*.log 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $list -or $list -match 'No such file') { throw 'no app log file yet' }
  return $list
}
function LatestLogHas([string]$needle) {
  $path = LatestLogPath
  $count = (& $Hdc shell "grep -c -F '$needle' '$path' 2>/dev/null" | Out-String).Trim()
  return ($count -match '^\d+' -and [int]$count -gt 0)
}
function LatestLogGrep([string[]]$needles) {
  $path = LatestLogPath
  $grepArgs = ($needles | ForEach-Object { "-e '$_'" }) -join ' '
  return (& $Hdc shell "grep -F $grepArgs '$path' 2>/dev/null" | Out-String)
}
function ExportOnce {
  Click 2840 1774 600
  Click 2840 27 2500
  $before = Probe
  $doneBefore = StatInt $before 'export_done'
  $failsBefore = StatInt $before 'export_fails'
  Click 2233 1882 3000
  $guard = Probe
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    Click 1736 1048 3000
    $guard = Probe
  }
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    Click 2840 1774 500
    Click 2840 27 2500
    Click 2233 1882 3000
    $guard = Probe
  }
  if ((StatInt $guard 'export_calls') -eq (StatInt $before 'export_calls')) {
    throw 'the export pane did not start an export'
  }
  $started = Get-Date
  $line = $guard
  $deadline = (Get-Date).AddSeconds(600)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    if ((AppPid) -notmatch '^\d+') { throw 'the app died during the export' }
    $line = Probe
    if ((StatInt $line 'export_fails') -gt $failsBefore) { throw "the export failed: $line" }
    if ((StatInt $line 'export_done') -gt $doneBefore) { break }
  }
  if ((StatInt $line 'export_done') -le $doneBefore) { throw 'the export did not finish within 600s' }
  return @{ Line = $line; Seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1) }
}

try {
  if ($Mode -eq 'startup') {
    & (Join-Path $PSScriptRoot 'startup89.ps1') -Runs $Runs -Wait $Wait -OutDir $OutDir
    return
  }

  if ($Mode -eq 'soak4k') {
    $results = @()
    $ok = 0
    $crash = 0
    for ($run = 1; $run -le $Runs; $run++) {
      $tag = '{0:d2}' -f $run
      $line = ''
      try {
        CleanStart 'concat-4k.json' 'bench-4k-h264.mp4'
        $cid = AppPid
        $imp = OpenProject
        Start-Sleep -Seconds 6
        $alive = ((AppPid) -match '^\d+')
        $gl = LatestLogHas 'previews draw on Maleoon 920 (Other, Gl)'
        $cpu = LatestLogHas 'previews draw on the CPU from here'
        if ($alive -and $gl -and (-not $cpu)) {
          $ok++
          $line = "$tag PASS alive=$alive preview=Gl import=$((StatInt $imp 'late_open_done'))"
        } else {
          $crash++
          $line = "$tag FAIL alive=$alive preview_gl=$gl preview_cpu=$cpu"
        }
      } catch {
        $crash++
        $line = "$tag FAIL $($_.Exception.Message)"
      }
      Write-Output $line
      $results += $line
      & $Hdc shell "aa force-stop $Bundle" | Out-Null
      Start-Sleep -Seconds 1
    }
    $summary = @(
      "mode: soak4k runs=$Runs"
      "pass=$ok fail=$crash"
      ($results -join "`n")
      'KEYBOARD89_SOAK_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output "KEYBOARD89_SOAK pass=$ok fail=$crash"
    return
  }

  $s = $Scenarios[$Mode]
  Write-Output "== scenario ${Mode}: $($s.Manifest) $($s.Width)x$($s.Height) $($s.Duration)s =="
  CleanStart $s.Manifest $s.Media
  Shot "r89-$Mode-00-welcome"
  if (-not (LatestLogHas 'drawing 107 cards on')) { throw 'the cards were not drawn at start' }
  if (-not (LatestLogHas 'Maleoon 920 (Gl)')) { throw 'the cards did not open on the GL backend' }
  Write-Output 'cards: drawn on Maleoon 920 (Gl)'

  $pid0 = AppPid
  $imp = OpenProject
  $manifestLine = (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: manifest assets=' | Select-Object -Last 1).Line
  Write-Output "manifest: $manifestLine"
  if ($manifestLine -notmatch 'assets=1 copied=1') { throw "the asset was not copied: $manifestLine" }
  Start-Sleep -Seconds 8
  if (-not (LatestLogHas 'previews draw on Maleoon 920 (Other, Gl)')) {
    throw 'the preview did not open on the GL backend'
  }
  if ((AppPid) -ne $pid0) { throw 'the app process changed while drawing the preview' }
  Shot "r89-$Mode-01-preview"
  Write-Output 'preview: Maleoon 920 (Other, Gl), app alive'

  & $Hdc shell "rm -f $FilesDir/Movies/*.mp4" | Out-Null
  $done = ExportOnce
  $mediaPath = Stat $done.Line 'last_export_path'
  if ($mediaPath -notmatch '^/data/storage/el2/base/haps/entry/files/Movies/.+\.mp4$') {
    throw "unexpected export path: $mediaPath"
  }
  $hostPath = $mediaPath.Replace('/data/storage/el2/base/', "/data/app/el2/100/base/$Bundle/")
  $sizeText = (& $Hdc shell "ls -l '$hostPath'" | Out-String).Trim()
  $sizeMatch = [regex]::Match($sizeText, '\s(\d+)\s+\d{4}-\d{2}-\d{2}')
  if (-not $sizeMatch.Success) { throw "export file missing: $sizeText" }
  $bytes = [int64]$sizeMatch.Groups[1].Value
  if ($bytes -lt 100000) { throw "export file too small: $bytes B" }
  $localMp4 = Join-Path $OutDir "r89-$Mode.mp4"
  & $Hdc file recv $hostPath $localMp4 | Out-Null
  Shot "r89-$Mode-02-export-done"
  Write-Output "export: $mediaPath $bytes B in $($done.Seconds)s"

  $mp4 = & python 'D:\MyData\Mywork_Files\concutharmony\port\tools\mp4info.py' $localMp4 | Out-String
  Write-Output "mp4info: $($mp4.Trim())"
  if ($mp4 -notmatch "`"width`": $($s.Width)") { throw "the export is not $($s.Width) wide: $mp4" }
  if ($mp4 -notmatch "`"height`": $($s.Height)") { throw "the export is not $($s.Height) high: $mp4" }
  if ($mp4 -notmatch "`"duration_s`": $($s.Duration)") { throw "the export is not $($s.Duration) seconds: $mp4" }

  Start-Sleep -Seconds 3
  $logText = LatestLogGrep @('drawing on Maleoon 920 (Other, Gl)', 'drawn on the CPU', 'WORK_FALLBACK', 'on the CPU')
  Write-Output "export log: $($logText.Trim())"
  if ($logText -notmatch 'drawing on Maleoon 920 \(Other, Gl\)') { throw "the export log does not name the GPU: $logText" }
  if ($logText -match 'drawn on the CPU') { throw "the export fell back to the CPU: $logText" }

  $summary = @(
    "mode: $Mode"
    "canvas: $($s.Width)x$($s.Height) $($s.Duration)s"
    "cards: 107 on Maleoon 920 (Gl)"
    "manifest: $manifestLine"
    'preview: Maleoon 920 (Other, Gl), app alive'
    "export: $mediaPath $bytes B in $($done.Seconds)s"
    "mp4: $($mp4.Trim() -replace "`n", ' ')"
    "export-log: $($logText.Trim() -replace "`n", ' ')"
    'KEYBOARD89_FLOW_DONE'
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
  Write-Output 'KEYBOARD89_FLOW_DONE'
} finally {
  Stop-Transcript | Out-Null
}
