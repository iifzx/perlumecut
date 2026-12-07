# Read UiProbe HUD uiStats line (ASCII only: PowerShell 5.1 reads BOM-less UTF-8 as ANSI).
param(
  [switch]$Keys
)

$ErrorActionPreference = 'Stop'
$Hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$Remote = '/data/local/tmp/uistats.json'
$Local = 'D:\MyData\Mywork_Files\concutharmony\port\testdata\uistats.json'

& $Hdc shell uitest dumpLayout -p $Remote | Out-Null
& $Hdc file recv $Remote $Local | Out-Null
$root = Get-Content -LiteralPath $Local -Raw -Encoding UTF8 | ConvertFrom-Json

$stack = [System.Collections.Stack]::new()
$stack.Push($root)
$line = $null
while ($stack.Count -gt 0) {
  $node = $stack.Pop()
  if ($null -ne $node.attributes -and $node.attributes.text) {
    $text = [string]$node.attributes.text
    $marker = $text.IndexOf('running=')
    if ($marker -ge 0) { $line = $text.Substring($marker); break }
  }
  if ($null -ne $node.children) { foreach ($child in $node.children) { $stack.Push($child) } }
}

if ($null -eq $line) { Write-Output 'NO_STATS (HUD hidden?)'; exit 1 }

if (-not $Keys) { Write-Output $line; exit 0 }

$wanted = @(
  'frames=', 'present_fails=', 'surface_events=', 'surface_binds=', 'present_skips=',
  'input_received=', 'input_dispatched=', 'input_dropped_down=', 'active_touch_id=', 'input_errors=', 'log_tail=',
  'key_received=', 'key_dispatched=', 'key_down=', 'key_up=', 'key_repeat=',
  'copy_calls=', 'clipboard_len=', 'paste_calls=', 'pasted_clips=', 'zoom_calls=', 'timeline_spp=',
  'chord_calls=', 'dispatch_calls=', 'blur_calls=', 'focus_typing=', 'focus_box=', 'last_chord=', 'last_action=', 'chord_gate=', 'clip_count=', 'selection_count=',
  'input_latency_p50_us=', 'input_latency_p95_us=', 'input_latency_p99_us=', 'input_latency_max_us=',
  'input_queue_p50_us=', 'input_queue_p95_us=', 'input_queue_max_us=',
  'frame_count=', 'frame_avg_us=', 'frame_p50_us=', 'frame_p95_us=', 'frame_p99_us=', 'frame_max_us=',
  'frame_jank=', 'frame_jank_pct=',
  'gl_binds=', 'gl_surface=', 'gl_surface_error=',
  'gl_render_count=', 'gl_render_avg_us=', 'gl_render_p50_us=', 'gl_render_p95_us=', 'gl_render_p99_us=', 'gl_render_max_us=',
  'gl_swap_count=', 'gl_swap_avg_us=', 'gl_swap_p50_us=', 'gl_swap_p95_us=', 'gl_swap_p99_us=', 'gl_swap_max_us=',
  'gl_render_over=', 'gl_swap_over=', 'gl_both_over='
)
$pairs = @()
foreach ($token in ($line -split ' ')) {
  foreach ($key in $wanted) {
    if ($token.StartsWith($key)) { $pairs += $token }
  }
}
Write-Output ($pairs -join ' ')
