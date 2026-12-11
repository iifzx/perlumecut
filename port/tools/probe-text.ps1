param([string]$Path, [int]$X0, [int]$Y0, [int]$X1, [int]$Y1)
Add-Type -AssemblyName System.Drawing
$b = [System.Drawing.Bitmap]::FromFile($Path)
$best = 0
$bc = $null
for ($y = $Y0; $y -le $Y1; $y++) {
  for ($x = $X0; $x -le $X1; $x++) {
    $c = $b.GetPixel($x, $y)
    $l = $c.R + $c.G + $c.B
    if ($l -gt $best) { $best = $l; $bc = $c }
  }
}
$b.Dispose()
Write-Output ("brightest RGB=({0},{1},{2}) hex=#{3:X2}{4:X2}{5:X2}" -f $bc.R, $bc.G, $bc.B, $bc.R, $bc.G, $bc.B)
