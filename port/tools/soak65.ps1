param(
  [int]$Minutes = 30,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r65'
)

$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Tools = 'D:\MyData\Mywork_Files\concutharmony\port\tools'
$Bundle = 'com.concutharmony.editor'
$HotX = 20
$HotY = 1850
$ClearLabel = -join [char[]]@(0x6e05, 0x7a7a, 0x7edf, 0x8ba1)
$RebuildLabel = -join [char[]]@(0x6a21, 0x62df, 0x20, 0x73, 0x75, 0x72, 0x66, 0x61, 0x63, 0x65, 0x20, 0x91cd, 0x5efa)

function Click([int]$x, [int]$y) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds 300
}

function Wake {
  & $Hdc shell uitest uiInput keyEvent 224 | Out-Null
}

function Shot([string]$name) {
  & $Hdc shell uitest screenCap -p "/data/local/tmp/$name.jpeg" | Out-Null
  & $Hdc file recv "/data/local/tmp/$name.jpeg" "$OutDir\$name.jpeg" | Out-Null
}

function GetButtons {
  $remote = '/data/local/tmp/r65-soak-layout.json'
  $local = "$OutDir\r65-soak-layout.json"
  for ($attempt = 0; $attempt -lt 3; $attempt++) {
    if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Force }
    & $Hdc shell uitest dumpLayout -p $remote | Out-Null
    & $Hdc file recv $remote $local | Out-Null
    if (Test-Path -LiteralPath $local) { break }
    Start-Sleep -Milliseconds 300
  }
  if (-not (Test-Path -LiteralPath $local)) { throw "dumpLayout failed: $remote" }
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
  Start-Sleep -Milliseconds 500
  return (GetButtons)
}

function Stats([string]$label) {
  $line = & "$Tools\stats.ps1" -Keys
  $pidText = (& $Hdc shell pidof $Bundle | Out-String).Trim()
  $mem = (& $Hdc shell "ps -p $pidText" | Out-String).Trim()
  Write-Output "SAMPLE[$label] pid=$pidText $line"
  Write-Output "PROC[$label] $mem"
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$started = Get-Date
$end = $started.AddMinutes($Minutes)
$buttons = EnsureHud
if (-not $buttons.ContainsKey($ClearLabel)) { throw 'HUD unavailable' }
Click $buttons[$ClearLabel].X $buttons[$ClearLabel].Y
Click $HotX $HotY
Start-Sleep -Milliseconds 500
Click 800 350
Start-Sleep -Seconds 1
$buttons = EnsureHud
Stats 'start'

$iteration = 0
$mediaToggle = $false
while ((Get-Date) -lt $end) {
  Start-Sleep -Seconds 60
  $iteration++
  Wake
  Start-Sleep -Milliseconds 700
  $elapsed = [int]((Get-Date) - $started).TotalSeconds
  if ($iteration % 10 -eq 0) {
    $buttons = EnsureHud
    if ($buttons.ContainsKey($RebuildLabel)) {
      Click $buttons[$RebuildLabel].X $buttons[$RebuildLabel].Y
      Start-Sleep -Seconds 2
    }
  }
  $buttons = EnsureHud
  Click $HotX $HotY
  Start-Sleep -Milliseconds 150
  if ($mediaToggle) { Click 100 291 } else { Click 100 245 }
  $mediaToggle = -not $mediaToggle
  Start-Sleep -Milliseconds 300
  Click $HotX $HotY
  Start-Sleep -Milliseconds 150
  $buttons = EnsureHud
  Stats ("t+$elapsed")
  if ($iteration % 5 -eq 0) { Shot ("r65-soak-t$elapsed") }
}

Wake
$buttons = EnsureHud
Stats 'end'
Shot 'r65-soak-end'
Write-Output "SOAK_DONE minutes=$Minutes iterations=$iteration"
