# R62 measurement: GL render/swap split + surface lifecycle. ASCII only.
param(
  [Parameter(Mandatory = $true)][string]$Scenario,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r62'
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Tools = 'D:\MyData\Mywork_Files\concutharmony\port\tools'
$Bundle = 'com.concutharmony.editor'
$HotX = 20
$HotY = 1850
$ClearLabel = -join [char[]]@(0x6e05, 0x7a7a, 0x7edf, 0x8ba1)
$SizeLabel = -join [char[]]@(0x5c3a, 0x5bf8, 0x20, 0x37, 0x32, 0x25)
$RestoreLabel = -join [char[]]@(0x5c3a, 0x5bf8, 0x8fd8, 0x539f)
$RebuildLabel = -join [char[]]@(0x6a21, 0x62df, 0x20, 0x73, 0x75, 0x72, 0x66, 0x61, 0x63, 0x65, 0x20, 0x91cd, 0x5efa)

function Click([int]$x, [int]$y) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds 250
}

function Shot([string]$name) {
  & $Hdc shell uitest screenCap -p "/data/local/tmp/$name.jpeg" | Out-Null
  & $Hdc file recv "/data/local/tmp/$name.jpeg" "$OutDir\$name.jpeg" | Out-Null
}

function GetButtons {
  $remote = '/data/local/tmp/r62_layout.json'
  $local = "$OutDir\r62_layout.json"
  & $Hdc shell uitest dumpLayout -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  $root = Get-Content -LiteralPath $local -Raw -Encoding UTF8 | ConvertFrom-Json
  $map = @{}
  $stack = [System.Collections.Stack]::new()
  $stack.Push($root)
  while ($stack.Count -gt 0) {
    $node = $stack.Pop()
    if ($null -ne $node.attributes) {
      $text = [string]$node.attributes.text
      $type = [string]$node.attributes.type
      if ($type -eq 'Button' -and $text.Length -gt 0) {
        $bounds = [string]$node.attributes.bounds
        $m = [regex]::Match($bounds, '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$')
        if ($m.Success) {
          $x = ([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2
          $y = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2
          $map[$text] = @{ X = [int]$x; Y = [int]$y }
        }
      }
    }
    if ($null -ne $node.children) { foreach ($child in $node.children) { $stack.Push($child) } }
  }
  return $map
}

function EnsureHud {
  $buttons = GetButtons
  if ($buttons.ContainsKey($ClearLabel)) { return $buttons }
  Click $HotX $HotY
  Start-Sleep -Milliseconds 400
  return (GetButtons)
}

function HideHud {
  Click $HotX $HotY
  Start-Sleep -Milliseconds 400
}

function Stats([string]$label) {
  $line = & "$Tools\stats.ps1" -Keys
  Write-Output "STATS[$label] $line"
}

function ResetMetrics($buttons) {
  Click $buttons[$ClearLabel].X $buttons[$ClearLabel].Y
  Start-Sleep -Milliseconds 400
}

switch ($Scenario) {
  'modal' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    Click 245 128
    Start-Sleep -Milliseconds 2600
    $b = EnsureHud
    Stats 'modal-open-gl'
    HideHud
    Start-Sleep -Milliseconds 300
    Shot 'r62-modal-gl'
  }
  'modal-idle' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    Start-Sleep -Seconds 5
    $b = EnsureHud
    Stats 'modal-idle-gl'
    HideHud
    Shot 'r62-modal-idle-gl'
  }
  'modal-isolated' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    Click 245 128
    Start-Sleep -Milliseconds 2600
    Click 2150 500
    Start-Sleep -Milliseconds 500
    Click $HotX $HotY
    Start-Sleep -Milliseconds 700
    Stats 'modal-isolated-gl'
    HideHud
    Shot 'r62-modal-isolated-gl'
  }
  'modal-idle-isolated' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    Click 245 128
    Start-Sleep -Seconds 5
    Click 2150 500
    Start-Sleep -Milliseconds 500
    Click $HotX $HotY
    Start-Sleep -Milliseconds 700
    Stats 'modal-idle-isolated-gl'
    HideHud
    Shot 'r62-modal-idle-isolated-gl'
  }
  'editor-swipe' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    & $Hdc shell uitest uiInput swipe 900 1500 1500 1500 300 | Out-Null
    Start-Sleep -Milliseconds 300
    & $Hdc shell uitest uiInput swipe 1500 1500 900 1500 300 | Out-Null
    Start-Sleep -Milliseconds 600
    $b = EnsureHud
    Stats 'editor-swipe-gl'
    HideHud
    Shot 'r62-editor-swipe-gl'
  }
  'swipe' {
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    & $Hdc shell uitest uiInput swipe 1700 1000 2150 1300 250 | Out-Null
    Start-Sleep -Milliseconds 300
    & $Hdc shell uitest uiInput swipe 2150 1300 1700 1000 250 | Out-Null
    Start-Sleep -Milliseconds 300
    & $Hdc shell uitest uiInput swipe 1700 700 2200 1500 250 | Out-Null
    Start-Sleep -Milliseconds 600
    $b = EnsureHud
    Stats 'swipe-gl'
    HideHud
    Shot 'r62-swipe-gl'
  }
  'resize' {
    $b = EnsureHud
    ResetMetrics $b
    Click $b[$SizeLabel].X $b[$SizeLabel].Y
    Start-Sleep -Milliseconds 2200
    $b = EnsureHud
    Stats 'size72-gl'
    HideHud
    Shot 'r62-size72-gl'
    $b = EnsureHud
    Click $b[$RestoreLabel].X $b[$RestoreLabel].Y
    Start-Sleep -Milliseconds 2200
    $b = EnsureHud
    Stats 'size100-gl'
    HideHud
    Shot 'r62-size100-gl'
  }
  'rebuild' {
    $b = EnsureHud
    ResetMetrics $b
    Click $b[$RebuildLabel].X $b[$RebuildLabel].Y
    Start-Sleep -Milliseconds 2600
    $b = EnsureHud
    Stats 'rebuild-gl'
    HideHud
    Shot 'r62-rebuild-gl'
    $b = EnsureHud
    ResetMetrics $b
    HideHud
    Click 245 128
    Start-Sleep -Milliseconds 2200
    $b = EnsureHud
    Stats 'rebuild-input-gl'
    HideHud
    Shot 'r62-rebuild-modal-gl'
  }
  'hud' {
    $b = EnsureHud
    Stats 'hud-gl'
    Shot 'r62-hud-gl'
  }
  default {
    Write-Output "unknown scenario $Scenario"
    exit 2
  }
}
