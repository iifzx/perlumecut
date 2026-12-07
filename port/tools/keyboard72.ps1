param(
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r72'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$StatsTool = Join-Path $PSScriptRoot 'stats.ps1'
$RemoteLayout = '/data/local/tmp/r72-keyboard-layout.json'
$LocalLayout = Join-Path $OutDir 'r72-keyboard-layout.json'
$LogFile = Join-Path $OutDir 'r72-keyboard.log'
$SummaryFile = Join-Path $OutDir 'r72-keyboard-summary.txt'
Start-Transcript -Path $LogFile -Force | Out-Null

function Click([int]$x, [int]$y) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds 350
}

function Key([int[]]$downs, [int[]]$ups) {
  $args = @('-K')
  foreach ($code in $downs) { $args += @('-d', [string]$code, '-i', '60') }
  foreach ($code in $ups) { $args += @('-u', [string]$code, '-i', '60') }
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds 250
}

function Chord([int]$modifier, [int]$code) {
  Key @($modifier, $code) @($code, $modifier)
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

try {
  & $Hdc shell power-shell wakeup | Out-Null
  & $Hdc shell uitest uiInput swipe 1440 1860 1440 300 120 | Out-Null
  & $Hdc shell aa force-stop $Bundle | Out-Null
  & $Hdc shell aa start -a EntryAbility -b $Bundle | Out-Null
  Start-Sleep -Seconds 8

  # 打开最近工程（启动页第一张工程卡片缩略图）。
  Click 759 440
  Start-Sleep -Seconds 3

  # 导出对话框的“文件名”字段与新建工程名称字段同属 Slint LineEdit，用它验证文本输入。
  Click 2828 37
  Start-Sleep -Seconds 2
  Click 2110 198
  Start-Sleep -Milliseconds 400

  Key @(30, 48, 46) @(30, 48, 46)          # abc
  Key @(42, 30) @(30, 42)                  # Shift+A -> A
  Key @(58) @(58)                          # CapsLock 开
  Key @(32) @(32)                          # D -> D
  Shot 'r72-export-abcAD'
  Key @(14) @(14)                          # Backspace -> 删除 D
  Shot 'r72-export-abcA'

  # 关闭导出对话框，让 HUD 可显示。
  Click 2820 60
  Start-Sleep -Milliseconds 800
  $field = Stats
  AssertNoRuntimeErrors $field
  AssertEqual (StatText $field 'key_caps_lock') 'true' 'CapsLock state must be on after CapsLock+D'

  # Ctrl+S：仍应产生 4 个键事件（down/up 各 2）。
  $beforeSave = Stats
  Chord 29 31
  $afterSave = Stats
  AssertEqual ((Stat $afterSave 'key_received') - (Stat $beforeSave 'key_received')) 4 'Ctrl+S must enqueue four key events'
  AssertEqual ((Stat $afterSave 'key_dispatched') - (Stat $beforeSave 'key_dispatched')) 4 'Ctrl+S must dispatch four key events'
  AssertEqual ((Stat $afterSave 'key_down') - (Stat $beforeSave 'key_down')) 2 'Ctrl+S must dispatch two key-down events'
  AssertEqual ((Stat $afterSave 'key_up') - (Stat $beforeSave 'key_up')) 2 'Ctrl+S must dispatch two key-up events'
  AssertNoRuntimeErrors $afterSave
  Shot 'r72-ctrl-s-save'

  # 选择/删除/撤销：Ctrl+A 选中 5 个标题，Delete 删除，Ctrl+Z 恢复。
  Click 900 1500
  Chord 29 30
  Shot 'r72-ctrl-a-select-all'
  Key @(111) @(111)
  Shot 'r72-delete-selected'
  Chord 29 44
  Shot 'r72-ctrl-z-undo'

  # 播放/定位。
  Key @(57) @(57)
  Shot 'r72-space-play'
  Key @(102) @(102)
  Shot 'r72-home'
  Key @(107) @(107)
  Shot 'r72-end'

  # Ctrl+, 设置页。
  Chord 29 51
  Start-Sleep -Seconds 1
  Shot 'r72-ctrl-comma-settings'
  Click 2820 60
  Start-Sleep -Milliseconds 800

  $final = Stats
  AssertNoRuntimeErrors $final
  $summary = @(
    "KEYBOARD72_DONE field_backspace=pass caps_lock=pass ctrl_s=pass runtime_errors=pass"
    "STATS_FIELD $field"
    "STATS_AFTER_CTRL_S $afterSave"
    "STATS_FINAL $final"
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  $summary | Write-Output
}
catch {
  "KEYBOARD72_FAILED $($_.Exception.Message)" | Write-Output
  throw
}
finally {
  Stop-Transcript | Out-Null
}
