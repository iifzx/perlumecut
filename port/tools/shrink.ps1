param([string]$Dir, [string[]]$Names, [int]$W = 1080, [int]$H = 720)
Add-Type -AssemblyName System.Drawing
foreach ($n in $Names) {
  $src = Join-Path $Dir "$n.jpeg"
  if (-not (Test-Path $src)) { continue }
  $b = [System.Drawing.Bitmap]::FromFile($src)
  $b2 = New-Object System.Drawing.Bitmap($b, $W, $H)
  $b2.Save((Join-Path $Dir "sm-$n.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $b.Dispose(); $b2.Dispose()
}
Write-Output "resized"
