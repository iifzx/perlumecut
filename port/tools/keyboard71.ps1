param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r71'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r71-keyboard-layout.json'
$LocalLayout = Join-Path $OutDir 'r71-keyboard-layout.json'
$LogFile = Join-Path $OutDir 'r71-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r71-keyboard-summary.txt'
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

function CtrlKey([int]$keyCode) {
  & $Hdc shell uinput -K -d 29 -i 120 -d $keyCode -i 120 -u $keyCode -i 120 -u 29 | Out-Null
  Start-Sleep -Seconds 1
}

try {
  & $Hdc shell uitest uiInput keyEvent 224 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 7
  EnsureHudHidden
  Click 759 440
  Start-Sleep -Seconds 3

  $baseline = Stats
  AssertNoRuntimeErrors $baseline
  CtrlKey 31
  $afterSave = Stats
  AssertEqual ((Stat $afterSave 'key_received') - (Stat $baseline 'key_received')) 4 'Ctrl+S must enqueue four key events'
  AssertEqual ((Stat $afterSave 'key_dispatched') - (Stat $baseline 'key_dispatched')) 4 'Ctrl+S must dispatch four key events'
  AssertEqual ((Stat $afterSave 'key_down') - (Stat $baseline 'key_down')) 2 'Ctrl+S must dispatch two key-down events'
  AssertEqual ((Stat $afterSave 'key_up') - (Stat $baseline 'key_up')) 2 'Ctrl+S must dispatch two key-up events'
  AssertNoRuntimeErrors $afterSave

  EnsureHudHidden
  CtrlKey 51
  Start-Sleep -Seconds 1
  Shot 'r71-keyboard-settings'
  Click 2820 60
  Start-Sleep -Seconds 1
  Shot 'r71-keyboard-editor'

  $final = Stats
  AssertNoRuntimeErrors $final
  $summary = @(
    "KEYBOARD_DONE ctrl_s=pass ctrl_comma=pass runtime_errors=pass"
    "STATS_BASELINE $baseline"
    "STATS_AFTER_CTRL_S $afterSave"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
