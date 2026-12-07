# 真机 UI 驱动（PowerShell 版，替代 bench-driver.js 的 Windows sleep 依赖）
# 用法：
#   .\drive.ps1 click "按钮文本前缀" [等待秒]
#   .\drive.ps1 read "文本前缀"
#   .\drive.ps1 texts
#   .\drive.ps1 shot 文件名
param(
  [Parameter(Mandatory = $true)][string]$Command,
  [string]$Prefix = '',
  [int]$Wait = 3
)

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Remote = '/data/local/tmp/concutharmony/live.json'
$Local = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\live.json'
$ShotDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata'

function Get-Layout {
  & $Hdc shell uitest dumpLayout -p $Remote | Out-Null
  & $Hdc file recv $Remote $Local | Out-Null
  Get-Content -LiteralPath $Local -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Get-Texts {
  $root = Get-Layout
  $items = [System.Collections.ArrayList]::new()
  $stack = [System.Collections.Stack]::new()
  $stack.Push($root)
  while ($stack.Count -gt 0) {
    $node = $stack.Pop()
    if ($null -ne $node.attributes -and $node.attributes.text) {
      [void]$items.Add([pscustomobject]@{ Text = [string]$node.attributes.text; Bounds = [string]$node.attributes.bounds })
    }
    if ($null -ne $node.children) {
      foreach ($child in $node.children) { $stack.Push($child) }
    }
  }
  return $items
}

function Get-Center([string]$Bounds) {
  $m = [regex]::Match($Bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  if (-not $m.Success) { throw "bad bounds: $Bounds" }
  $x = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
  $y = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
  return @($x, $y)
}

function Find-One([string]$TextPrefix) {
  $hit = (Get-Texts) | Where-Object { $_.Text.StartsWith($TextPrefix) } | Select-Object -First 1
  if ($null -eq $hit) { throw "text not found: $TextPrefix" }
  return $hit
}

switch ($Command) {
  'click' {
    $hit = Find-One $Prefix
    $center = Get-Center $hit.Bounds
    & $Hdc shell uitest uiInput click $center[0] $center[1] | Out-Null
    Write-Output "clicked '$($hit.Text)' at $($center[0]),$($center[1])"
    Start-Sleep -Seconds $Wait
    $deadline = (Get-Date).AddSeconds(180)
    while ((Get-Date) -lt $deadline) {
      $busy = (Get-Texts) | Where-Object { $_.Text.EndsWith('…') } | Select-Object -First 1
      if ($null -eq $busy) { break }
      Start-Sleep -Seconds 2
    }
    $results = (Get-Texts) | Where-Object {
      $_.Text.StartsWith('[') -or $_.Text.StartsWith('PASS') -or $_.Text.StartsWith('WARN') -or $_.Text.StartsWith('FAIL')
    }
    if ($results) { $results | ForEach-Object { $_.Text } } else { Write-Output '(no result text)' }
  }
  'read' {
    $hit = Find-One $Prefix
    Write-Output $hit.Text
  }
  'texts' {
    (Get-Texts) | ForEach-Object { "[$($_.Bounds)] $($_.Text)" }
  }
  'shot' {
    $remoteShot = '/data/local/tmp/concutharmony/shot.jpeg'
    & $Hdc shell snapshot_display -f $remoteShot | Out-Null
    & $Hdc file recv $remoteShot (Join-Path $ShotDir "$Prefix.jpeg") | Out-Null
    Write-Output "saved $Prefix.jpeg"
  }
  default { throw "unknown command: $Command" }
}
