# 回归比对：编码前像素摘要 + MP4 强锚点 + framemd5 帧级校验 + PSNR 定量
# 用法：
#   .\regress.ps1 -Ref a.mp4 -New b.mp4
#   .\regress.ps1 -Ref a.mp4 -New b.mp4 -RefDiag a.diag.txt -NewDiag b.diag.txt
#   .\regress.ps1 -Ref 4k-a.mp4 -New 4k-b.mp4 -MaxDiffFrames 48 -MinPsnr 50
# 退出码：0 逐字节相同；1 像素一致后的稀疏编码波动；2 像素输入不同、非稀疏或可见差异
param(
  [Parameter(Mandatory = $true)][string]$Ref,
  [Parameter(Mandatory = $true)][string]$New,
  [string]$RefDiag = '',
  [string]$NewDiag = '',
  [int]$MaxDiffFrames = 10,
  [double]$MinPsnr = 45.0,
  [string]$Out = ''
)

$ErrorActionPreference = 'Stop'
$Ffmpeg = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\ffmpeg\ffmpeg-9.1-essentials_build\bin\ffmpeg.exe'

function Get-Hash([string]$Path) {
  (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-FrameMd5([string]$Path, [string]$Dest) {
  $lines = & $Ffmpeg -hide_banner -loglevel error -i $Path -f framemd5 - 2>$null
  if ($LASTEXITCODE -ne 0) { throw "framemd5 failed: $Path" }
  [IO.File]::WriteAllText($Dest, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
  return ,$lines
}

function Get-Psnr([string]$A, [string]$B) {
  $previousPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $raw = & $Ffmpeg -hide_banner -loglevel info -i $A -i $B -lavfi psnr -f null - 2>&1
  $exitCode = $LASTEXITCODE
  $ErrorActionPreference = $previousPreference
  if ($exitCode -ne 0) { return $null }
  $line = ($raw | Select-String -Pattern 'PSNR y:' | Select-Object -Last 1).Line
  if (-not $line) { return $null }
  $m = [regex]::Match($line, 'average:([0-9.]+|inf)')
  $avg = if ($m.Success -and $m.Groups[1].Value -ne 'inf') { [double]$m.Groups[1].Value } else { [double]::PositiveInfinity }
  return [pscustomobject]@{ Line = $line.Trim(); Average = $avg }
}

function Get-InputHashes([string]$Path) {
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
  return [pscustomobject]@{ Frames = $frameList; Values = $valueList }
}

if ([bool]$RefDiag -ne [bool]$NewDiag) { throw 'RefDiag and NewDiag must be provided together' }

$report = [System.Collections.Generic.List[string]]::new()
$report.Add("# regression: $(Split-Path -Leaf $Ref) vs $(Split-Path -Leaf $New)")
$report.Add("ref: $Ref")
$report.Add("new: $New")
$report.Add("ref sha256: $(Get-Hash $Ref)")
$report.Add("new sha256: $(Get-Hash $New)")
$gateText = if ($RefDiag) {
  "input pixels identical; output diff <= $MaxDiffFrames frames and avg PSNR >= $MinPsnr dB"
} else {
  "input pixels not checked; output diff <= $MaxDiffFrames frames and avg PSNR >= $MinPsnr dB"
}
$report.Add("gate: $gateText")

$sameFile = $report[3].Substring(12) -eq $report[4].Substring(12)
$verdict = ''
$code = 0

if ($sameFile) {
  $report.Add('file: IDENTICAL (MP4 SHA256 equal)')
  $verdict = 'PASS · 逐字节相同'
} else {
  $report.Add('file: DIFFERENT (MP4 SHA256 mismatch)')

  if ($RefDiag) {
    $refHashes = Get-InputHashes $RefDiag
    $newHashes = Get-InputHashes $NewDiag
    $report.Add("input hashes: ref=$($refHashes.Values.Count) new=$($newHashes.Values.Count)")
    if ($refHashes.Values.Count -eq 0 -or $newHashes.Values.Count -eq 0) {
      $report.Add('input pixels: FAIL · no input hash lines (entry built without hashInput?)')
      $verdict = 'FAIL · 缺编码前像素摘要'
      $code = 2
    } elseif ($refHashes.Values.Count -ne $newHashes.Values.Count) {
      $report.Add('input pixels: FAIL · frame counts differ')
      $verdict = 'FAIL · 编码前像素帧数不同'
      $code = 2
    } else {
      $inputDiffs = [System.Collections.Generic.List[int]]::new()
      for ($i = 0; $i -lt $refHashes.Values.Count; $i++) {
        if ($refHashes.Values[$i] -ne $newHashes.Values[$i] -or $refHashes.Frames[$i] -ne $newHashes.Frames[$i]) {
          $inputDiffs.Add($refHashes.Frames[$i])
        }
      }
      if ($inputDiffs.Count -eq 0) {
        $report.Add('input pixels: IDENTICAL (all pre-encode NV12 hashes equal)')
      } else {
        $report.Add("input pixels: DIFFERENT ($($inputDiffs.Count) frames, first=$($inputDiffs[0]))")
        $verdict = 'FAIL · 编码前像素不同，不能按编码器变体放行'
        $code = 2
      }
    }
  }

  if ($code -ne 2) {
    $refFrames = Get-FrameMd5 $Ref "$env:TEMP\regress-ref.framemd5"
    $newFrames = Get-FrameMd5 $New "$env:TEMP\regress-new.framemd5"
    $refData = $refFrames | Where-Object { $_ -notmatch '^#' -and $_.Trim() -ne '' }
    $newData = $newFrames | Where-Object { $_ -notmatch '^#' -and $_.Trim() -ne '' }
    $report.Add("frames: ref=$($refData.Count) new=$($newData.Count)")

    $diffs = [System.Collections.Generic.List[int]]::new()
    $n = [Math]::Min($refData.Count, $newData.Count)
    for ($i = 0; $i -lt $n; $i++) {
      $refHash = ($refData[$i] -split ',')[-1].Trim()
      $newHash = ($newData[$i] -split ',')[-1].Trim()
      if ($refHash -ne $newHash) { $diffs.Add($i) }
    }

    if ($diffs.Count -eq 0 -and $refData.Count -eq $newData.Count) {
      $report.Add('frames: IDENTICAL (all frame MD5 equal; container or metadata drift only)')
      $verdict = 'PASS · 像素逐帧相同，仅容器差异'
      $code = 1
    } elseif ($refData.Count -ne $newData.Count) {
      $report.Add("frames: $($diffs.Count) differ before count mismatch")
      $verdict = 'FAIL · 输出帧数不同'
      $code = 2
    } else {
      $first = $diffs[0]
      $last = $diffs[$diffs.Count - 1]
      $report.Add("frames: $($diffs.Count) differ · first=$first last=$last")
      $psnr = Get-Psnr $New $Ref
      if ($psnr) {
        $report.Add("psnr: $($psnr.Line)")
        if ($psnr.Average -ge $MinPsnr -and $diffs.Count -le $MaxDiffFrames) {
          $verdict = "WARN · 稀疏编码波动（$($diffs.Count)/$($refData.Count) 帧，avg >= $MinPsnr dB）"
          $code = 1
        } elseif ($psnr.Average -ge $MinPsnr) {
          $verdict = "FAIL · 非稀疏差异（$($diffs.Count)/$($refData.Count) 帧 > $MaxDiffFrames）"
          $code = 2
        } elseif ($psnr.Average -ge 35) {
          $verdict = "FAIL · 可见差异（平均 PSNR < $MinPsnr dB）"
          $code = 2
        } else {
          $verdict = 'FAIL · 画面回归（平均 PSNR < 35dB）'
          $code = 2
        }
      } else {
        $verdict = 'FAIL · 帧不一致且 PSNR 不可用'
        $code = 2
      }
    }
  }
}
$report.Add("verdict: $verdict")

$text = ($report -join "`n") + "`n"
if ($Out) { [IO.File]::WriteAllText($Out, $text, [Text.UTF8Encoding]::new($false)) }
Write-Output $text.TrimEnd()
exit $code
