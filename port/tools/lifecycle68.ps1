# Repeated foreground/background transitions and two-finger input regression.
param(
  [int]$Cycles = 24,
  [int]$MultiTouchRounds = 6,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r70'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r70-lifecycle-layout.json'
$LocalLayout = Join-Path $OutDir 'r70-lifecycle-layout.json'
$LogFile = Join-Path $OutDir 'r70-lifecycle.log'
$SummaryFile = Join-Path $OutDir 'r70-lifecycle-summary.txt'
Start-Transcript -Path $LogFile -Force | Out-Null

function Click([int]$x, [int]$y) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds 350
}

function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
}

function Wait-App {
  for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $pidText = (& $Hdc shell pidof $Bundle | Out-String).Trim()
    if ($pidText) { return $pidText }
    Start-Sleep -Milliseconds 500
  }
  throw "application did not start: $Bundle"
}

function DumpLayout {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    if (Test-Path -LiteralPath $LocalLayout) { Remove-Item -LiteralPath $LocalLayout -Force }
    & $Hdc shell uitest dumpLayout -p $RemoteLayout | Out-Null
    & $Hdc file recv $RemoteLayout $LocalLayout | Out-Null
    if (Test-Path -LiteralPath $LocalLayout) { return }
    Start-Sleep -Milliseconds 300
  }
  throw "dumpLayout failed: $RemoteLayout"
}

function EnsureHud {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    DumpLayout
    $text = Get-Content -LiteralPath $LocalLayout -Raw -Encoding UTF8
    if ($text.Contains('running=')) { return }
    Click 20 1850
    Start-Sleep -Milliseconds 500
  }
  throw 'HUD unavailable'
}

function EnsureHudHidden {
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    DumpLayout
    $text = Get-Content -LiteralPath $LocalLayout -Raw -Encoding UTF8
    if (-not $text.Contains('running=')) { return }
    Click 20 1850
    Start-Sleep -Milliseconds 500
  }
  throw 'HUD did not hide'
}

function Stats {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    EnsureHud
    $line = (& $StatsTool -Keys | Out-String).Trim()
    if ($line -and -not $line.StartsWith('NO_STATS')) { return $line }
    Click 20 1850
    Start-Sleep -Milliseconds 500
  }
  throw "stats unavailable: $line"
}

function StatText([string]$line, [string]$name) {
  $match = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $match.Success) { throw "missing stat $name in: $line" }
  return $match.Groups[1].Value
}

function Stat([string]$line, [string]$name) {
  return [int64](StatText $line $name)
}

function AssertEqual($actual, $expected, [string]$message) {
  if ($actual -ne $expected) { throw "$message (actual=$actual expected=$expected)" }
}

function AssertNoRuntimeErrors([string]$line) {
  AssertEqual (Stat $line 'input_errors') 0 'input_errors must remain zero'
  AssertEqual (Stat $line 'present_fails') 0 'present_fails must remain zero'
  AssertEqual (StatText $line 'gl_surface_error') 'none' 'gl_surface_error must remain none'
}

function ProbeClick {
  EnsureHudHidden
  Click 800 350
  Start-Sleep -Milliseconds 250
}

try {
  & $Hdc shell uitest uiInput keyEvent 224 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  $appPid = Wait-App
  Write-Output "APP_PID $appPid"
  Start-Sleep -Seconds 4
  EnsureHudHidden
  Click 759 440
  Start-Sleep -Seconds 3
  ProbeClick
  $baseline = Stats
  AssertNoRuntimeErrors $baseline
  if ((Stat $baseline 'input_dispatched') -lt 4) { throw "recent project open did not dispatch touch: $baseline" }
  Write-Output "STATS_BASELINE $baseline"

  for ($i = 1; $i -le $Cycles; $i++) {
    $before = Stats
    & $Hdc shell uitest uiInput keyEvent Home | Out-Null
    Start-Sleep -Milliseconds 700
    & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
    Start-Sleep -Seconds 1
    ProbeClick
    $after = Stats
    $dispatchedDelta = (Stat $after 'input_dispatched') - (Stat $before 'input_dispatched')
    if ($dispatchedDelta -lt 2) { throw "lifecycle cycle $i did not dispatch touch: delta=$dispatchedDelta" }
    AssertEqual (Stat $after 'active_touch_id') -1 "lifecycle cycle $i left an active touch"
    AssertNoRuntimeErrors $after
    Write-Output "LIFECYCLE cycle=$i/$Cycles dispatched_delta=$dispatchedDelta"
  }

  for ($i = 1; $i -le $MultiTouchRounds; $i++) {
    $before = Stats
    & $Hdc shell uinput -T -m 800 700 1200 700 900 700 900 700 -k 0 400 | Out-Null
    Start-Sleep -Milliseconds 700
    $after = Stats
    $droppedDelta = (Stat $after 'input_dropped_down') - (Stat $before 'input_dropped_down')
    AssertEqual $droppedDelta 1 "multi-touch round $i must reject exactly one secondary DOWN"
    AssertEqual (Stat $after 'active_touch_id') -1 "multi-touch round $i left an active touch"
    AssertNoRuntimeErrors $after
    ProbeClick
    $recovered = Stats
    $recoveredDelta = (Stat $recovered 'input_dispatched') - (Stat $after 'input_dispatched')
    if ($recoveredDelta -lt 2) { throw "multi-touch round $i did not recover: delta=$recoveredDelta" }
    AssertEqual (Stat $recovered 'input_dropped_down') (Stat $after 'input_dropped_down') "recovery click $i dropped input"
    AssertNoRuntimeErrors $recovered
    Write-Output "MULTITOUCH round=$i/$MultiTouchRounds dropped_delta=$droppedDelta recovery_delta=$recoveredDelta"
  }

  EnsureHudHidden
  Shot 'r70-lifecycle-final'
  $final = Stats
  AssertNoRuntimeErrors $final
  Shot 'r70-lifecycle-hud'
  $summary = @(
    "INPUT_LIFECYCLE_DONE cycles=$Cycles multitouch_rounds=$MultiTouchRounds"
    "STATS_BASELINE $baseline"
    "STATS_FINAL $final"
    "ASSERTIONS lifecycle_touch=pass secondary_down_rejected=pass recovery_click=pass runtime_errors=pass"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "INPUT_LIFECYCLE_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
