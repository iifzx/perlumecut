param(
  [int]$Runs = 6,
  [int]$Wait = 25,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r88'
)

# r88 启动探针：只做“清数据 → 启动 → 等 N 秒”，量 GPU 开设备窗口的裸崩溃率
# 与卡片缓存落地数量。用来区分崩溃发生在启动画卡片，还是打开工程时的预览设备。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$CardsDir = "$FilesDir/app.concat.editor/cards"
$LogFile = Join-Path $OutDir 'r88-startup.log'
$SummaryFile = Join-Path $OutDir 'r88-startup-summary.txt'
Start-Transcript -Path $LogFile -Force | Out-Null

function AppPid { return (& $Hdc shell "pidof $Bundle" | Out-String).Trim() }
function CardCount {
  $out = (& $Hdc shell "ls $CardsDir 2>/dev/null | wc -l" | Out-String).Trim()
  if ($out -match '^\d+') { return [int]$out }
  return 0
}
function CardLine {
  $log = (& $Hdc shell "ls -1t $FilesDir/app.concat.editor/logs/*.log 2>/dev/null | head -1" | Out-String).Trim()
  if (-not $log -or $log -match 'No such file') { return '' }
  return (& $Hdc shell "grep -F 'drawing 107 cards on' '$log' 2>/dev/null | tail -1" | Out-String).Trim()
}
function CrashReport {
  $name = ((& $Hdc shell "ls -1t /data/log/faultlog/faultlogger 2>/dev/null" | Out-String) -split "`n" |
    Where-Object { $_ -match 'com\.concutharmony\.editor' } | Select-Object -First 1)
  if (-not $name) { return '' }
  $name = $name.Trim()
  & $Hdc file recv "/data/log/faultlog/faultlogger/$name" (Join-Path $OutDir "r88-startup-$name") 2>&1 | Out-Null
  return $name
}

$results = @()
$pass = 0
$crash = 0
try {
  for ($run = 1; $run -le $Runs; $run++) {
    $tag = '{0:d2}' -f $run
    & $Hdc shell 'hilog -r' | Out-Null
    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 1
    & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
    Start-Sleep -Seconds 1
    & $Hdc shell 'power-shell wakeup' | Out-Null
    & $Hdc shell 'power-shell timeout -o 600000' | Out-Null
    $started = Get-Date
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    $diedAt = -1
    for ($i = 1; $i -le $Wait; $i++) {
      Start-Sleep -Seconds 1
      if ((AppPid) -notmatch '^\d+') { $diedAt = $i; break }
    }
    $elapsed = [int]((Get-Date) - $started).TotalSeconds
    $cards = CardCount
    $cardLine = CardLine
    $backend = if ($cardLine -match '\((Gl|Vulkan|Metal|Dx12|BrowserWebGpu)\)') { $Matches[1] } else { '?' }
    $lock = (& $Hdc shell "ls $FilesDir/gpu-open.lock 2>/dev/null" | Out-String).Trim()
    $lockThere = ($lock -and $lock -notmatch 'No such file')
    if ($diedAt -ge 0) {
      $crash++
      $report = CrashReport
      $line = "$tag CRASH ${elapsed}s died_at=${diedAt}s cards=$cards backend=$backend lock=$lockThere report=$report"
    } else {
      $pass++
      $line = "$tag PASS ${elapsed}s cards=$cards backend=$backend lock=$lockThere"
    }
    $results += $line
    Write-Output $line
    & $Hdc shell "aa force-stop $Bundle" | Out-Null
  }
} finally {
  $summary = @(
    "mode: startup runs=$Runs wait=${Wait}s"
    "pass=$pass fail=0 crash=$crash"
    ($results -join "`n")
    'STARTUP88_DONE'
  )
  $summary | Set-Content -LiteralPath $SummaryFile -Encoding ASCII
  Stop-Transcript | Out-Null
  Write-Output "STARTUP88 pass=$pass crash=$crash out=$OutDir"
}
