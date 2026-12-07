# Official asset zero-rewrite check: upstream concat vs fork (ui/locales/cards/text-presets).
# ASCII only (PowerShell 5.1 reads non-BOM UTF-8 comments as GBK).
param(
  [string]$Upstream = 'D:\MyData\Mywork_Files\concutharmony\concat-upstream\src\crates\concat',
  [string]$Fork = 'D:\MyData\Mywork_Files\concutharmony\port\engine\crates\concat'
)

$ErrorActionPreference = 'Stop'
$total = 0
$diffFiles = 0
foreach ($sub in @('ui', 'locales', 'cards', 'text-presets')) {
  $left = Join-Path $Upstream $sub
  $right = Join-Path $Fork $sub
  $a = Get-ChildItem -LiteralPath $left -Recurse -File | ForEach-Object {
    "$($_.FullName.Substring($left.Length))|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())"
  }
  $b = Get-ChildItem -LiteralPath $right -Recurse -File | ForEach-Object {
    "$($_.FullName.Substring($right.Length))|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())"
  }
  $diff = @(Compare-Object -ReferenceObject $a -DifferenceObject $b)
  $total += $b.Count
  $diffFiles += $diff.Count
  Write-Output ("{0}: upstream={1} fork={2} diff={3}" -f $sub, $a.Count, $b.Count, $diff.Count)
  foreach ($line in $diff | Select-Object -First 5) {
    Write-Output ("  {0} {1}" -f $line.SideIndicator, $line.InputObject)
  }
}
Write-Output ("TOTAL fork_files={0} diff_entries={1}" -f $total, $diffFiles)
if ($diffFiles -gt 0) { exit 1 }
exit 0
