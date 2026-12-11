# r162：M3-b2/M3-c 真机驱动（2880x1920 物理坐标）
# 用法：powershell -File r162.ps1 -Action shot -Name home
param(
  [string]$Action = "shot",
  [string]$Name = "s",
  [int]$X = 0,
  [int]$Y = 0,
  [int]$X2 = 0,
  [int]$Y2 = 0,
  [string]$Text = ""
)

$ErrorActionPreference = "Stop"
$Hdc = "D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
$Bundle = "com.perlumecut.editor"
$OutDir = "D:\MyData\Mywork_Files\concutharmony\port\testdata\r162"

function Hdc-Shell([string]$cmd) {
  & $Hdc shell $cmd | Out-Null
}

function Snap([string]$name) {
  $remote = "/data/local/tmp/r162-$name.jpeg"
  & $Hdc shell "uitest screenCap -p $remote" | Out-Null
  & $Hdc file recv $remote "$OutDir\$name.jpeg" | Out-Null
  Write-Output "shot: $OutDir\$name.jpeg"
}

switch ($Action) {
  "shot"   { Snap $Name }
  "click"  { Hdc-Shell "uitest uiInput click $X $Y"; Write-Output "click $X $Y" }
  "swipe"  { Hdc-Shell "uitest uiInput swipe $X $Y $X2 $Y2 400"; Write-Output "swipe $X $Y -> $X2 $Y2" }
  "tab"    { Hdc-Shell "uitest uiInput keyEvent 2049"; Write-Output "tab" }
  "enter"  { Hdc-Shell "uitest uiInput keyEvent 2054"; Write-Output "enter" }
  "back"   { Hdc-Shell "uitest uiInput keyEvent 2"; Write-Output "back" }
  "start"  { & $Hdc shell "aa force-stop $Bundle" | Out-Null
             & $Hdc shell "aa start -b $Bundle -a EntryAbility" | Out-Null
             Write-Output "started" }
  "startps" { & $Hdc shell "aa force-stop $Bundle" | Out-Null
              & $Hdc shell "aa start -b $Bundle -a EntryAbility --ps fontScaleTest $Text" | Out-Null
              Write-Output "started fontScaleTest=$Text" }
  "text"   { Hdc-Shell "uitest uiInput inputText $X $Y `"$Text`""; Write-Output "text $Text at $X,$Y" }
  default  { Write-Output "unknown action $Action" }
}
