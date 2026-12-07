param(
  [ValidateSet('breaker', 'lru', 'soak')][string]$Mode = 'breaker',
  [int]$Runs = 20,
  [string]$OutDir = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\r86'
)

# r86：① GPU 开设备熔断（上一轮死在开设备 → 本轮 CPU 安全启动）；
#      ② picked 配额按 recents.json 的 openedAt 做 LRU 淘汰（mtime 与 LRU 故意相反）。
# 两个场景都从 bm clean -d 起步，互不污染；断言与截图落到 outdir。
$ErrorActionPreference = 'Stop'
$OutDir = [IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Bundle = 'com.concutharmony.editor'
$FilesDir = '/data/app/el2/100/base/com.concutharmony.editor/haps/entry/files'
$Remote = '/storage/media/100/local/files/Docs/Documents/r78proj'
$Local = 'D:\MyData\Mywork_Files\concutharmony\tmp-tools\r82proj'
$LogFile = Join-Path $OutDir "r86-$Mode.log"
$SummaryFile = Join-Path $OutDir "r86-$Mode-summary.txt"
Start-Transcript -Path $LogFile -Force | Out-Null

function Wake {
  & $Hdc shell power-shell wakeup | Out-Null
  Start-Sleep -Milliseconds 300
}
function Click([int]$x, [int]$y, [int]$wait = 500) {
  & $Hdc shell uitest uiInput click $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function DoubleClick([int]$x, [int]$y, [int]$wait = 1200) {
  & $Hdc shell uitest uiInput doubleClick $x $y | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Chord([int]$modifier, [int]$code, [int]$wait = 1000) {
  $args = @('-K', '-d', [string]$modifier, '-i', '60', '-d', [string]$code, '-i', '60', '-u', [string]$code, '-i', '60', '-u', [string]$modifier, '-i', '60')
  & $Hdc shell uinput @args | Out-Null
  Start-Sleep -Milliseconds $wait
}
function Shot([string]$name) {
  $remote = "/data/local/tmp/$name.png"
  $local = Join-Path $OutDir "$name.png"
  & $Hdc shell uitest screenCap -p $remote | Out-Null
  & $Hdc file recv $remote $local | Out-Null
  Write-Output "shot $name"
}
function AppPid { return (& $Hdc shell "pidof $Bundle" | Out-String).Trim() }
function InForeground {
  $dump = & $Hdc shell 'aa dump -a' 2>&1 | Out-String
  $at = $dump.IndexOf($Bundle)
  if ($at -lt 0) { return $false }
  $state = [regex]::Match($dump.Substring($at), 'state #(\w+)')
  return ($state.Success -and $state.Groups[1].Value -eq 'FOREGROUND')
}
function StartApp {
  Wake
  & $Hdc shell "power-shell timeout -o 600000" | Out-Null
  if ((AppPid) -notmatch '^\d+') {
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 4
  }
  for ($attempt = 0; $attempt -lt 6; $attempt++) {
    if (InForeground) { break }
    & $Hdc shell "aa start -a EntryAbility -b $Bundle" | Out-Null
    Start-Sleep -Seconds 3
  }
  if (-not (InForeground)) { throw 'the app would not come to the foreground' }
  Start-Sleep -Seconds 9
}
function Probe {
  for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $lines = & $Hdc shell "hilog -x" 2>&1 | Select-String -Pattern 'uiProbe: probe copy_calls='
    if ($lines) {
      $last = ($lines | Select-Object -Last 1).Line
      $marker = $last.IndexOf('copy_calls=')
      if ($marker -ge 0) { return $last.Substring($marker).Trim() }
    }
    Start-Sleep -Seconds 2
  }
  throw 'probe unavailable'
}
function Stat([string]$line, [string]$name) {
  $m = [regex]::Match($line, [regex]::Escape($name) + '=([^ ]+)')
  if (-not $m.Success) { throw "missing stat $name in: $line" }
  return $m.Groups[1].Value
}
function LogTailHas([string]$needle) {
  # Rust 的 log::warn! 只进 RingLog，hilog 里没有；HUD 的 statsText 带 log_tail，
  # 所以从无障碍树读整段，而不是从 hilog 的 probe 行读。HUD 15 秒自动收起，
  # 读之前先把它叫回来。
  ShowHud
  $layout = DumpLayout
  $attrs = FindNodeContains $layout 'log_tail='
  if (-not $attrs) { throw 'the HUD stats text is not on screen' }
  $text = $attrs.text.ToString()
  $m = [regex]::Match($text, 'log_tail=(.*)$')
  if (-not $m.Success) { return $false }
  $tail = $m.Groups[1].Value
  # HUD 把日志里的空格换成下划线、换行换成 _|_；两种写法都认。
  return ($tail.Contains($needle) -or $tail.Contains($needle.Replace(' ', '_')))
}
function StatInt([string]$line, [string]$name) { return [int64](Stat $line $name) }
function BoundsCenter([string]$bounds) {
  $m = [regex]::Match($bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
  if (-not $m.Success) { return $null }
  return @([int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2), [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2))
}
function FindNode($node, [string]$text, [bool]$withChecked) {
  if ($node.attributes) {
    $attrs = $node.attributes
    $hasChecked = $attrs.PSObject.Properties.Name -contains 'checked'
    if (-not $withChecked -or $hasChecked) {
      if ($attrs.text -and $attrs.text.ToString().StartsWith($text)) { return $attrs }
    }
  }
  foreach ($child in $node.children) {
    $found = FindNode $child $text $withChecked
    if ($found) { return $found }
  }
  return $null
}
function FindNodeContains($node, [string]$needle) {
  if ($node.attributes -and $node.attributes.text -and $node.attributes.text.ToString().Contains($needle)) {
    return $node.attributes
  }
  foreach ($child in $node.children) {
    $found = FindNodeContains $child $needle
    if ($found) { return $found }
  }
  return $null
}
function FindNodeExact($node, [string]$text) {
  if ($node.attributes -and $node.attributes.text -and $node.attributes.text.ToString() -eq $text) {
    return $node.attributes
  }
  foreach ($child in $node.children) {
    $found = FindNodeExact $child $text
    if ($found) { return $found }
  }
  return $null
}
function DumpLayout {
  & $Hdc shell "uitest dumpLayout -p /data/local/tmp/r86layout.json" | Out-Null
  & $Hdc file recv /data/local/tmp/r86layout.json "$env:TEMP\r86layout.json" | Out-Null
  return (Get-Content -LiteralPath "$env:TEMP\r86layout.json" -Raw | ConvertFrom-Json)
}
function EnsureHudButton([string]$text) {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $layout = DumpLayout
    $attrs = FindNode $layout $text $false
    if ($attrs) { return (BoundsCenter $attrs.bounds) }
    Click 22 1843 400
    Start-Sleep -Milliseconds 400
  }
  throw "HUD button not found: $text"
}
function ShowHud {
  for ($attempt = 0; $attempt -lt 4; $attempt++) {
    $layout = DumpLayout
    if (FindNode $layout 'GPU 熔断' $false) {
      # 刚换页时节点先到、布局后到，点太早会落到 XComponent 上。
      Start-Sleep -Milliseconds 600
      return
    }
    Click 22 1843 600
    Start-Sleep -Milliseconds 800
  }
  throw 'the HUD would not show its buttons'
}
function ClickHudUntil([string]$text, [scriptblock]$verify, [int]$tries = 4) {
  for ($attempt = 0; $attempt -lt $tries; $attempt++) {
    $point = EnsureHudButton $text
    if (-not $point) { throw "HUD button bounds unreadable: $text" }
    Click $point[0] $point[1] 700
    Start-Sleep -Milliseconds 900
    if (& $verify) {
      Write-Output "clicked HUD button $text"
      return
    }
    Start-Sleep -Milliseconds 500
  }
  throw "HUD button $text did not take effect"
}
function ClickRow([string]$text) {
  $layout = DumpLayout
  $attrs = FindNode $layout $text $true
  if (-not $attrs) { $attrs = FindNode $layout $text $false }
  if (-not $attrs) { throw "row not found in picker: $text" }
  $point = BoundsCenter $attrs.bounds
  if (-not $point) { throw "row bounds unreadable: $text $($attrs.bounds)" }
  Click $point[0] $point[1] 700
}
function ClickButtonAny([string[]]$texts, [int]$wait = 800) {
  $layout = DumpLayout
  foreach ($text in $texts) {
    # 先精确匹配：'选择' 不能命中标题 '选择路径'。
    $attrs = FindNodeExact $layout $text
    if (-not $attrs) { $attrs = FindNode $layout $text $false }
    if ($attrs) {
      $point = BoundsCenter $attrs.bounds
      if ($point) {
        Click $point[0] $point[1] $wait
        return
      }
    }
  }
  throw "none of the buttons were found: $($texts -join ',')"
}
function CleanStart([string]$manifest) {
  Wake
  & $Hdc shell "hilog -r" | Out-Null
  & $Hdc shell "aa force-stop $Bundle" | Out-Null
  Start-Sleep -Seconds 1
  & $Hdc shell "bm clean -n $Bundle -d" | Out-Null
  Start-Sleep -Seconds 1
  if ($manifest) {
    & $Hdc file send "$Local\$manifest" "$Remote/concat.json" | Out-Null
  }
  StartApp
}
function OpenProject {
  $o0 = Probe
  Chord 29 24 2500
  $o1 = Probe
  if (([int64](Stat $o1 'menu_calls')) - ([int64](Stat $o0 'menu_calls')) -ne 1) { throw 'Ctrl+O must fire the binding once' }
  if ((Stat $o1 'last_menu') -ne 'open') { throw 'Ctrl+O must arrive as open' }
  # 选择器可能停在“主页/快速访问”，也可能记得上次的 Documents；先找工程行，
  # 找不到就双击快速访问的第一项“文档”（2880×1920 下的固定图标位）。
  $layout = DumpLayout
  if (-not (FindNode $layout 'r78proj' $false)) {
    DoubleClick 584 579 1200
    Start-Sleep -Milliseconds 800
  }
  ClickRow 'r78proj'
  ClickButtonAny @('选择', 'Select') 200
  $died = $false
  $imp = $null
  for ($i = 0; $i -lt 30; $i++) {
    if ((AppPid) -notmatch '^\d+') { $died = $true; break }
    $imp = Probe
    if ((StatInt $imp 'late_open_done') -ge 1) { break }
    Start-Sleep -Seconds 1
  }
  if ($died) { throw 'the app died during import' }
  return $imp
}
function LastLog([string]$pattern) {
  $line = (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern $pattern | Select-Object -Last 1).Line
  return $line
}

try {
  if ($Mode -eq 'breaker') {
    Write-Output '== scenario breaker =='
    CleanStart 'concat-multi.json'
    ShowHud
    $verifyLock = {
      $value = (& $Hdc shell "ls -l $FilesDir/gpu-open.lock" | Out-String).Trim()
      return ($value -and $value -notmatch 'No such file')
    }
    ClickHudUntil 'GPU 熔断' $verifyLock
    Start-Sleep -Seconds 2
    $lock = (& $Hdc shell "ls -l $FilesDir/gpu-open.lock" | Out-String).Trim()
    if (-not $lock -or $lock -match 'No such file') { throw 'the breaker fixture did not write gpu-open.lock' }
    Write-Output "fixture: $lock"
    Shot 'r86-breaker-00-lock-written'

    & $Hdc shell "aa force-stop $Bundle" | Out-Null
    Start-Sleep -Seconds 2
    StartApp
    if ((AppPid) -notmatch '^\d+') { throw 'the app did not survive the safe start' }

    $logSays = $false
    try { $logSays = LogTailHas 'gpu: the last launch died while opening a device' } catch { }
    if (-not $logSays) {
      # 启动 warn 可能已被后续 wgpu 日志挤出 200 行环；结论以证据文件为准。
      Write-Output 'startup warn rotated out of the 200-line ring; reading the evidence file'
    } else {
      Write-Output 'safe-start warn found in the HUD log tail'
    }

    $diedLine = (& $Hdc shell "ls -1t $FilesDir/gpu-open-died-*.txt" | Out-String).Trim()
    if (-not $diedLine -or $diedLine -match 'No such file') { throw 'no gpu-open-died evidence file' }
    $died = ($diedLine -split "`n")[0].Trim()
    if ($died -notmatch '^/') { $died = "$FilesDir/$died" }
    $evidenceText = (& $Hdc shell "cat $died" | Out-String)
    if ($evidenceText -notmatch 'decision=CPU') { throw "the evidence file does not record the CPU decision: $evidenceText" }
    Write-Output "evidence: $died"
    Write-Output "evidence text: $($evidenceText.Trim())"
    $stillLocked = (& $Hdc shell "ls -l $FilesDir/gpu-open.lock" | Out-String).Trim()
    if ($stillLocked -and $stillLocked -notmatch 'No such file') { throw 'gpu-open.lock must be consumed by the safe start' }
    Shot 'r86-breaker-01-safe-start'

    $imp = OpenProject
    $manifest = LastLog 'uiProbe: manifest assets='
    if (-not $manifest) { throw 'no manifest line after opening the project' }
    Write-Output "manifest: $manifest"
    if ($manifest -notmatch 'assets=4 copied=4') { throw "the four assets were not copied: $manifest" }
    Start-Sleep -Seconds 3
    if (-not (LogTailHas 'gpu: previews draw on the CPU from here')) {
      throw 'the preview never reported the CPU rung'
    }
    $cpu = 'gpu: previews draw on the CPU from here (see probe log_tail)'
    Write-Output "cpu: $cpu"
    if ((AppPid) -notmatch '^\d+') { throw 'the app died while drawing the CPU preview' }
    Shot 'r86-breaker-02-cpu-preview'

    $summary = @(
      'mode: breaker'
      "lock: $lock"
      "safe-start: decision=CPU"
      "evidence: $died"
      "evidence text: $($evidenceText.Trim())"
      "manifest: $manifest"
      "cpu: $cpu"
      'project-visible: see r86-breaker-02-cpu-preview.png'
      'KEYBOARD86_BREAKER_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output 'KEYBOARD86_BREAKER_DONE'
  }

  if ($Mode -eq 'lru') {
    Write-Output '== scenario lru =='
    CleanStart ''
    Shot 'r86-lru-00-welcome'
    ShowHud
    $verifyFixture = { return [bool](LastLog 'picked lru fixture') }
    ClickHudUntil 'LRU 夹具' $verifyFixture
    Start-Sleep -Seconds 4

    $fixture = LastLog 'picked lru fixture'
    if (-not $fixture) { throw 'no lru fixture log' }
    Write-Output "fixture: $fixture"
    $gc = LastLog 'picked gc scanned='
    if (-not $gc) { throw 'no picked gc summary line' }
    Write-Output "gc: $gc"
    foreach ($field in @('scanned=4', 'removed=2', 'evicted=2', 'evicted_lru=2', 'recent=4', 'protected=r86lrud')) {
      if ($gc -notmatch [regex]::Escape($field)) { throw "gc summary missing $field : $gc" }
    }
    $evicted = (& $Hdc shell 'hilog -x' 2>&1 | Select-String -Pattern 'uiProbe: picked gc evicted r86lru' | ForEach-Object { $_.Line })
    Write-Output ("evicted lines: " + ($evicted -join ' | '))
    $evictedA = ($evicted | Where-Object { $_ -match 'r86lrua' -and $_ -match 'rule=lru' }).Count
    $evictedB = ($evicted | Where-Object { $_ -match 'r86lrub' -and $_ -match 'rule=lru' }).Count
    if ($evictedA -lt 1 -or $evictedB -lt 1) { throw 'LRU must evict r86lrua and r86lrub (the oldest opened), not by mtime' }
    if (($evicted | Where-Object { $_ -match 'r86lruc|r86lrud' }).Count -gt 0) { throw 'LRU must keep r86lruc and r86lrud' }
    $list = (& $Hdc shell "ls -1 $FilesDir/picked" | Out-String)
    Write-Output "picked: $list"
    foreach ($name in @('r86lruc', 'r86lrud')) {
      if ($list -notmatch $name) { throw "protected/kept directory missing: $name" }
    }
    foreach ($name in @('r86lrua', 'r86lrub')) {
      if ($list -match $name) { throw "evicted directory still present: $name" }
    }
    $recents = (& $Hdc shell "cat $FilesDir/app.concat.editor/recents.json" | Out-String)
    if ($recents -match 'r86lru') { throw 'the lru fixture left fake entries in recents.json' }
    Shot 'r86-lru-01-evicted'

    $summary = @(
      'mode: lru'
      "fixture: $fixture"
      "gc: $gc"
      "evicted: $($evicted -join ' | ')"
      "picked: $($list.Trim())"
      'recents-restored: yes'
      'KEYBOARD86_LRU_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output 'KEYBOARD86_LRU_DONE'
  }
  if ($Mode -eq 'soak') {
    Write-Output "== scenario soak runs=$Runs =="
    $results = @()
    $pass = 0
    $crash = 0
    $fail = 0
    for ($run = 1; $run -le $Runs; $run++) {
      $tag = '{0:d2}' -f $run
      $started = Get-Date
      $status = 'PASS'
      $detail = ''
      try {
        CleanStart 'concat-hd.json'
        $imp = OpenProject
        $manifest = LastLog 'uiProbe: manifest assets='
        if (-not $manifest) { throw 'no manifest line after opening the project' }
        if ($manifest -notmatch 'assets=1 copied=1 bytes=105907551') {
          throw "the 1080p asset was not copied: $manifest"
        }
        if ((AppPid) -notmatch '^\d+') { throw 'the app died after import' }
        if ($run -eq 1) { Shot 'r86-soak-01' }
        $pass++
      } catch {
        $detail = $_.Exception.Message
        if ((AppPid) -notmatch '^\d+') {
          $status = 'CRASH'
          $crash++
          $faultName = ((& $Hdc shell "ls -1t /data/log/faultlog/faultlogger" | Out-String) -split "`n" |
            Where-Object { $_ -match 'com\.concutharmony\.editor' } | Select-Object -First 1)
          if ($faultName) {
            $faultName = $faultName.Trim()
            & $Hdc file recv "/data/log/faultlog/faultlogger/$faultName" (Join-Path $OutDir "r86-soak-$tag-$faultName") 2>&1 | Out-Null
            $detail = "$detail | fault=$faultName"
          }
          try { Shot "r86-soak-$tag-crash" } catch { }
        } else {
          $status = 'FAIL'
          $fail++
        }
      }
      $elapsed = [int]((Get-Date) - $started).TotalSeconds
      $line = "$tag $status ${elapsed}s $detail"
      $results += $line
      Write-Output $line
    }
    $summary = @(
      "mode: soak runs=$Runs"
      "pass=$pass fail=$fail crash=$crash"
      ($results -join "`n")
      'KEYBOARD86_SOAK_DONE'
    )
    $summary | Set-Content -LiteralPath $SummaryFile -Encoding utf8
    Write-Output "SOAK pass=$pass fail=$fail crash=$crash"
    Write-Output 'KEYBOARD86_SOAK_DONE'
  }
} finally {
  Stop-Transcript | Out-Null
}
