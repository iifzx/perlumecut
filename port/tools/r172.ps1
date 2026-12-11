param([string]$Name = 'r172')
$ErrorActionPreference = 'Stop'
$root = 'D:\MyData\Mywork_Files\concutharmony'
$hdc = 'D:\Program Files\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$env:DEVECO_SDK_HOME = 'D:\Program Files\DevEco Studio\sdk'
$env:JAVA_HOME = 'D:\Program Files\DevEco Studio\jbr'
$env:Path = "D:\Program Files\DevEco Studio\tools\node;D:\Program Files\DevEco Studio\jbr\bin;$env:Path"

Push-Location "$root\projects"
node "D:\Program Files\DevEco Studio\tools\hvigor\bin\hvigorw.js" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon 2>&1 |
  Tee-Object -FilePath "$root\.workbuddy\hap-$Name.log" | Select-Object -Last 8
if ($LASTEXITCODE -ne 0) { Pop-Location; throw 'build failed' }
Pop-Location

$hap = "$root\projects\entry\build\default\outputs\default\entry-default-signed.hap"
& $hdc shell "aa force-stop com.perlumecut.editor" | Out-Null
Start-Sleep -Milliseconds 700
& $hdc install -r $hap | Out-Null
& $hdc shell "power-shell wakeup" | Out-Null
Start-Sleep -Milliseconds 400
& $hdc shell "power-shell timeout -o 1800000" | Out-Null
& $hdc shell "aa start -a EntryAbility -b com.perlumecut.editor" | Out-Null
Start-Sleep -Seconds 8
& $hdc shell "snapshot_display -f /data/local/tmp/$Name.jpeg" | Out-Null
& $hdc file recv "/data/local/tmp/$Name.jpeg" "$root\.shots\$Name.jpeg" | Out-Null
Write-Output "shot $root\.shots\$Name.jpeg"
