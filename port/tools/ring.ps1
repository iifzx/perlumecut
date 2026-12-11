param([string]$Path)
Add-Type -AssemblyName System.Drawing
$bmp = [System.Drawing.Bitmap]::FromFile($Path)
$minX = 99999; $minY = 99999; $maxX = -1; $maxY = -1; $n = 0
for ($y = 0; $y -lt $bmp.Height; $y += 2) {
  for ($x = 0; $x -lt $bmp.Width; $x += 2) {
    $c = $bmp.GetPixel($x, $y)
    # ArkUI focus ring ~ #007DFF / #0A59F7
    if ($c.B -gt 200 -and $c.R -lt 110 -and $c.G -gt 80 -and $c.G -lt 170) {
      $n++
      if ($x -lt $minX) { $minX = $x }
      if ($x -gt $maxX) { $maxX = $x }
      if ($y -lt $minY) { $minY = $y }
      if ($y -gt $maxY) { $maxY = $y }
    }
  }
}
$bmp.Dispose()
if ($n -eq 0) { Write-Output "noring" } else {
  # reported bbox scaled back to physical (sample step 2)
  Write-Output ("ring n=$n bbox=({0},{1})-({2},{3}) physical=({4},{5})-({6},{7})" -f $minX,$minY,$maxX,$maxY,($minX*2.6667),($minY*2.6667),($maxX*2.6667),($maxY*2.6667))
}
