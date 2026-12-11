# r168 · 把开发素材推进设备沙箱
#
# 4K/长片样片与自检 ONNX 已移出 HAP（合计 88 MB），包里只留生产资源。
# 需要在设备上跑 Player 的 7/8/10/13/14/15 这些样片页，或者跑人声分离自检时，
# 先执行本脚本把 port/testdata/hap-assets 推到应用的沙箱目录。
#
#   powershell -File port\tools\stage-demo-assets.ps1
#   powershell -File port\tools\stage-demo-assets.ps1 -Bundle com.perlumecut.editor
#
# 目标路径（与 ArkTS 里的约定一致）：
#   files/<name>.mp4            Player.prepareVideo 直接命中，不再读 rawfile
#   files/selftest/<name>.onnx  UiProbe.stageVoiceSelftest 命中，自检与模型播种继续可用

param(
    [string]$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe',
    [string]$Bundle = 'com.perlumecut.editor'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSScriptRoot
$assets = Join-Path $here 'testdata\hap-assets'
if (-not (Test-Path -LiteralPath $assets)) {
    throw "assets not found: $assets"
}
if (-not (Test-Path -LiteralPath $Hdc)) {
    throw "hdc not found: $Hdc"
}

$filesDir = "/data/app/el2/100/base/$Bundle/files"
& $Hdc shell "mkdir -p $filesDir/selftest" | Out-Null

$pushed = 0
Get-ChildItem -LiteralPath $assets -Recurse -File | ForEach-Object {
    $relative = $_.FullName.Substring($assets.Length).TrimStart('\')
    $remoteRel = $relative -replace '\\', '/'
    & $Hdc file send $_.FullName "$filesDir/$remoteRel" | Out-Null
    $pushed++
    Write-Output ("  {0,-34} {1,7:N1} MB" -f $remoteRel, ($_.Length / 1MB))
}
Write-Output "staged $pushed file(s) to $filesDir"
