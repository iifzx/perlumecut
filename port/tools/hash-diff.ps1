# 比较两份 diag 的编码前 NV12 逐帧摘要（docs/40）
# 用法：
#   .\hash-diff.ps1 -A v48-80a.diag.txt -B v48-81a.diag.txt [-Out cmp.txt]
# 退出码：0 = 逐帧相同，1 = 有差异，2 = 缺摘要或帧数不等。
param(
  [Parameter(Mandatory = $true)][string]$A,
  [Parameter(Mandatory = $true)][string]$B,
  [string]$Out = ''
)

$ErrorActionPreference = 'Stop'

function Read-Hashes([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { throw "missing diag: $Path" }
  $lines = Select-String -LiteralPath $Path -Pattern 'input hash frame \d+:'
  $frameList = [System.Collections.Generic.List[int]]::new()
  $valueList = [System.Collections.Generic.List[string]]::new()
  foreach ($line in $lines) {
    $m = [regex]::Match($line.Line, 'input hash frame (\d+): y ([0-9a-fA-F]+) uv ([0-9a-fA-F]+)')
    if ($m.Success) {
      $frameList.Add([int]$m.Groups[1].Value)
      $valueList.Add("y=$($m.Groups[2].Value) uv=$($m.Groups[3].Value)")
    }
  }
  [pscustomobject]@{ Frames = $frameList; Values = $valueList }
}

$left = Read-Hashes $A
$right = Read-Hashes $B
$report = [System.Collections.Generic.List[string]]::new()
$report.Add("A: $A ($($left.Values.Count) frames)")
$report.Add("B: $B ($($right.Values.Count) frames)")

$code = 0
if ($left.Values.Count -eq 0 -or $right.Values.Count -eq 0) {
  $report.Add('verdict: FAIL · no input hash lines (entry built without hashInput?)')
  $code = 2
} elseif ($left.Values.Count -ne $right.Values.Count) {
  $report.Add("verdict: FAIL · frame counts differ ($($left.Values.Count) vs $($right.Values.Count))")
  $code = 2
} else {
  $differ = 0
  $first = -1
  $shown = 0
  for ($i = 0; $i -lt $left.Values.Count; $i++) {
    if ($left.Values[$i] -ne $right.Values[$i] -or $left.Frames[$i] -ne $right.Frames[$i]) {
      if ($first -lt 0) { $first = $left.Frames[$i] }
      $differ++
      if ($shown -lt 10) {
        $report.Add("frame $($left.Frames[$i]): A $($left.Values[$i]) | B $($right.Values[$i])")
        $shown++
      }
    }
  }
  if ($differ -eq 0) {
    $report.Add('verdict: PASS · pre-encode NV12 pixels identical, every frame')
  } else {
    $report.Add("verdict: DIFF · $differ of $($left.Values.Count) frames differ, first=$first")
    $code = 1
  }
}

if ($Out) {
  [IO.File]::WriteAllText($Out, (($report -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
}
$report | ForEach-Object { Write-Output $_ }
exit $code
