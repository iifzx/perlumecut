param([string]$Path, [string]$Dest, [int]$X, [int]$Y, [int]$W, [int]$H, [int]$Zoom = 3)
Add-Type -AssemblyName System.Drawing
$src = [System.Drawing.Bitmap]::FromFile($Path)
$rect = New-Object System.Drawing.Rectangle($X, $Y, $W, $H)
$crop = $src.Clone($rect, $src.PixelFormat)
$big = New-Object System.Drawing.Bitmap(($W * $Zoom), ($H * $Zoom))
$g = [System.Drawing.Graphics]::FromImage($big)
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$g.DrawImage($crop, 0, 0, $big.Width, $big.Height)
$g.Dispose()
$big.Save($Dest, [System.Drawing.Imaging.ImageFormat]::Png)
$crop.Dispose(); $big.Dispose(); $src.Dispose()
Write-Output "crop -> $Dest"
