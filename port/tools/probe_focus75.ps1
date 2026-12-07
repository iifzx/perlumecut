param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r75-focus'
)
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$LocalLayout = Join-Path $OutDir 'layout.json'

function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Key([int[]]$downs, [int[]]$ups) {
  $args = @('-K')
  foreach ($code in $downs) { $args += @('-d', [string]$code, '-i', '60') }
  foreach ($code in $ups) { $args += @('-u', [string]$code, '-i', '60') }
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds 300
}
function Chord([int]$modifier, [int]$code) { Key @($modifier, $code) @($code, $modifier) }
function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"; $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}
function StatsText {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    & $Hdc shell uitest dumpLayout -p '/data/local/tmp/focus-layout.json' | Out-Null
    & $Hdc file recv '/data/local/tmp/focus-layout.json' $LocalLayout | Out-Null
    $text = Get-Content -LiteralPath $LocalLayout -Raw -Encoding UTF8
    if ($text.Contains('running=')) {
      $line = (& $StatsTool -Keys | Out-String).Trim()
      if ($line -and -not $line.StartsWith('NO_STATS')) { return $line }
    }
    Click 20 1850 500
  }
  throw 'no stats'
}
function Text([string]$line, [string]$name) {
  $m = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $m.Success) { return '?' }
  return $m.Groups[1].Value
}
function Show([string]$label, [string]$line) {
  $chord = Text $line 'last_chord'; $action = Text $line 'last_action'; $gate = Text $line 'chord_gate'
  $calls = Text $line 'chord_calls'; $clips = Text $line 'clip_count'; $sel = Text $line 'selection_count'
  Write-Output "$label chord=$chord action=$action gate=$gate calls=$calls clips=$clips sel=$sel"
}

try {
  & $Hdc shell power-shell wakeup | Out-Null
  & $Hdc shell uitest uiInput swipe 1440 1860 1440 300 120 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 20
  Click 759 440 3000
  Shot 'f00-open'
  $s = StatsText; Show 'open' $s

  # A: no click, Ctrl+=
  Chord 29 13; Start-Sleep -Milliseconds 400
  $s = StatsText; Show 'a-no-click' $s
  Shot 'f01-no-click'

  # B: click empty timeline lane, Ctrl+=
  Click 700 1600 600
  Chord 29 13; Start-Sleep -Milliseconds 400
  $s = StatsText; Show 'b-empty-lane' $s
  Shot 'f02-empty-lane'

  # C: click preview area, Ctrl+=
  Click 900 1000 600
  Chord 29 13; Start-Sleep -Milliseconds 400
  $s = StatsText; Show 'c-preview' $s
  Shot 'f03-preview'

  # D: click a clip, Shift+Backspace
  Click 400 1402 700
  $before = StatsText; Show 'd-before-ripple' $before
  Key @(42, 14) @(14, 42); Start-Sleep -Milliseconds 600
  $s = StatsText; Show 'd-after-ripple' $s
  Shot 'f04-clip-ripple'

  # E: click the tab strip, Ctrl+=
  Click 423 1302 600
  Chord 29 13; Start-Sleep -Milliseconds 400
  $s = StatsText; Show 'e-tab-strip' $s
  Shot 'f05-tab-strip'
}
catch {
  "FOCUS_PROBE_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
