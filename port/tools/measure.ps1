# One measurement pass for the raster-scale curve. ASCII only.
# Usage: .\measure.ps1 -Label "s100"
param([string]$Label = 'run')

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r59'
$Tools = 'D:\MyData\Mywork_Files\concutharmony\port\tools'

function Shot([string]$name) {
  & $Hdc shell snapshot_display -f "/data/local/tmp/$name.jpeg" | Out-Null
  & $Hdc file recv "/data/local/tmp/$name.jpeg" "$OutDir\$name.jpeg" | Out-Null
}

function Click([int]$x, [int]$y) { & $Hdc shell uitest uiInput click $x $y | Out-Null }

# input pass
Click 253 292
Start-Sleep -Milliseconds 400
Click 40 1875
Start-Sleep -Milliseconds 400
& $Hdc shell uitest uiInput swipe 1700 1000 2150 1300 250 | Out-Null
Start-Sleep -Milliseconds 300
& $Hdc shell uitest uiInput swipe 2150 1300 1700 1000 250 | Out-Null
Start-Sleep -Milliseconds 400
Click 40 1875
Start-Sleep -Seconds 1
$input = & "$Tools\stats.ps1" -Keys
Write-Output "INPUT[$Label] $input"

# modal pass
Click 253 292
Start-Sleep -Milliseconds 400
Click 40 1875
Start-Sleep -Milliseconds 500
Click 245 128
Start-Sleep -Seconds 2
Click 40 1875
Start-Sleep -Seconds 1
$frame = & "$Tools\stats.ps1" -Keys
Write-Output "FRAME[$Label] $frame"
Shot "$Label-modal"
