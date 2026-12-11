# r162 设置页 Tab 走查（不点空白，避免误触卡片 / 关浮层）
param([string]$Prefix = "s", [int]$Count = 12, [string]$Dir = "D:\MyData\Mywork_Files\concutharmony\port\testdata\r162")
$hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
Add-Type -AssemblyName System.Drawing

function Shot([string]$name) {
  $remote = "/data/local/tmp/w-$name.jpeg"
  & $hdc shell "uitest screenCap -p $remote" | Out-Null
  $local = Join-Path $Dir "$name.jpeg"
  & $hdc file recv $remote $local | Out-Null
  return $local
}

function DiffBox([string]$a, [string]$b) {
  $ia = [System.Drawing.Bitmap]::FromFile($a)
  $ib = [System.Drawing.Bitmap]::FromFile($b)
  if ($ia.Width -ne $ib.Width) { $ia.Dispose(); $ib.Dispose(); return "size-mismatch" }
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
  $w = $ia.Width
  $ia.Dispose(); $ib.Dispose()
  if ($n -eq 0) { return "nochange" }
  $k = 2880.0 / $w
  return ("n={0} img=({1},{2})-({3},{4}) phys=({5:N0},{6:N0})-({7:N0},{8:N0})" -f $n, $minX, $minY, $maxX, $maxY, ($minX * $k), ($minY * $k), ($maxX * $k), ($maxY * $k))
}

$prev = Shot "$Prefix-0"
Write-Output "$Prefix-0 base"
foreach ($i in 1..$Count) {
  & $hdc shell "uitest uiInput keyEvent 2049" | Out-Null
  Start-Sleep -Milliseconds 200
  $cur = Shot "$Prefix-$i"
  Write-Output ("{0}-{1}: {2}" -f $Prefix, $i, (DiffBox $prev $cur))
  $prev = $cur
}
