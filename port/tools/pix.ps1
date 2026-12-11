param([string]$Path, [int]$X, [int]$Y, [int]$W, [int]$H, [int]$Step = 1)
Add-Type -AssemblyName System.Drawing
$src = [System.Drawing.Bitmap]::FromFile($Path)
$y = $Y
while ($y -lt ($Y + $H)) {
    $x = $X
    $line = ""
    while ($x -lt ($X + $W)) {
        $c = $src.GetPixel($x, $y)
        $line = $line + ("{0:D3},{1:D3},{2:D3} " -f $c.R, $c.G, $c.B)
        $x = $x + $Step
    }
    Write-Output ("y={0}: {1}" -f $y, $line)
    $y = $y + $Step
}
$src.Dispose()
