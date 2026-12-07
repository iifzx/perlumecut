# r146 driver: M8 #7 成片分享（导出完成页 Share）。
# Actions: start | stop | click:x,y[,wait] | key:code | shot:name | wait:ms | log[:lines]
param(
  [string]$Actions = '',
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r146'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}

function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 1800000" | Out-Null
  & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
  Start-Sleep -Seconds 6
  $pid = (& $Hdc shell "pidof $Bundle" | Out-String).Trim()
  Write-Output "pid=$pid"
}

function StopApp {
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Milliseconds 800
  Write-Output 'force-stopped'
}

function Click([int]$x, [int]$y, [int]$wait = 800) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
  Write-Output "click $x,$y"
}

function Key([int]$code, [int]$wait = 800) {
  & $Hdc shell uinput -K -d $code -i 60 -u $code | Out-Null
  Start-Sleep -Milliseconds $wait
  Write-Output "key $code"
}

function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.jpeg"
  $local = Join-Path $OutDir "$name.jpeg"
  & $Hdc shell "snapshot_display -f $remote" | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}

function Log([int]$lines = 40) {
  & $Hdc shell "hilog -x" | Select-String -Pattern 'concat|uiProbe' | Select-Object -Last $lines |
    ForEach-Object { $_.Line }
}

foreach ($action in ($Actions -split '\s+')) {
  if ($action -eq '') { continue }
  $name, $rest = $action -split ':', 2
  switch ($name) {
    'start' { StartApp }
    'stop' { StopApp }
    'click' {
      $parts = $rest -split ','
      $wait = if ($parts.Length -gt 2) { [int]$parts[2] } else { 800 }
      Click ([int]$parts[0]) ([int]$parts[1]) $wait
    }
    'key' { Key ([int]$rest) }
    'shot' { Shot $rest }
    'wait' { Start-Sleep -Milliseconds ([int]$rest); Write-Output "wait $rest" }
    'log' { $n = if ($rest) { [int]$rest } else { 40 }; Log $n }
    default { throw "unknown action $action" }
  }
}
