# 2h/3h/4h 运行时长采样调度（独立进程运行，结果追加到 r33/runtime-log.txt）
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$log = Join-Path 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r33' 'runtime-scheduler.log'
$targets = @(
  [pscustomobject]@{ Label = 'up120'; Minutes = 120 },
  [pscustomobject]@{ Label = 'up180'; Minutes = 180 },
  [pscustomobject]@{ Label = 'up240'; Minutes = 240 }
)
foreach ($t in $targets) {
  Add-Content -LiteralPath $log -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] schedule $($t.Label) at $($t.Minutes)min"
  try {
    & (Join-Path $here 'sample-runtime.ps1') -Label $t.Label -TargetMinutes $t.Minutes 2>&1 |
      ForEach-Object { "$_" } | Add-Content -LiteralPath $log
  } catch {
    Add-Content -LiteralPath $log -Value "[$(Get-Date -Format 'HH:mm:ss')] FAILED $($t.Label): $($_.Exception.Message)"
  }
}
Add-Content -LiteralPath $log -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] schedule complete"
