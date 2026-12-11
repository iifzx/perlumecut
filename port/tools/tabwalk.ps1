# r162 Tab 走查：逐次 Tab 截图并给出与上一帧的差异 bbox（焦点环位置）
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
$dir = "D:\MyData\Mywork_Files\concutharmony\port\testdata\r162"
Add-Type -AssemblyName System.Drawing

function Shot([string]$name) {
  $remote = "/data/local/tmp/t-$name.jpeg"
  & $hdc shell "uitest screenCap -p $remote" | Out-Null
  $local = Join-Path $dir "$name.jpeg"
  & $hdc file recv $remote $local | Out-Null
  return $local
}

function DiffBox([string]$a, [string]$b) {
  $ia = [System.Drawing.Bitmap]::FromFile($a)
  $ib = [System.Drawing.Bitmap]::FromFile($b)
  $minX = 99999; $minY = 99999; $maxX = -1; $maxY = -1; $n = 0
  for ($y = 0; $y -lt $ia.Height; $y += 2) {
    for ($x = 0; $x -lt $ia.Width; $x += 2) {
      $ca = $ia.GetPixel($x, $y); $cb = $ib.GetPixel($x, $y)
      if ([math]::Abs($ca.R - $cb.R) -gt 40 -or [math]::Abs($ca.G - $cb.G) -gt 40 -or [math]::Abs($ca.B - $cb.B) -gt 40) {
        $n++
        if ($x -lt $minX) { $minX = $x }; if ($x -gt $maxX) { $maxX = $x }
        if ($y -lt $minY) { $minY = $y }; if ($y -gt $maxY) { $maxY = $y }
      }
    }
  }
  $ia.Dispose(); $ib.Dispose()
  if ($n -eq 0) { return "nochange" }
  return ("n=$n img=({0},{1})-({2},{3}) phys=({4:N0},{5:N0})-({6:N0},{7:N0})" -f $minX, $minY, $maxX, $maxY, ($minX * 2.6667), ($minY * 2.6667), ($maxX * 2.6667), ($maxY * 2.6667))
}

# 清焦点：点空白（主面板下方）
& $hdc shell "uitest uiInput click 1500 1250" | Out-Null
Start-Sleep -Milliseconds 500
$prev = Shot "t0"
Write-Output "t0 base"
foreach ($i in 1..12) {
  & $hdc shell "uitest uiInput keyEvent 2049" | Out-Null
  Start-Sleep -Milliseconds 180
  $cur = Shot "t$i"
  Write-Output ("t{0}: {1}" -f $i, (DiffBox $prev $cur))
  $prev = $cur
}
