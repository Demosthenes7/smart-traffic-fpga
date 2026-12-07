$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$quartus='D:\1Z_2026EDA\quartus\bin64\quartus_sh.exe'
if(-not(Test-Path -LiteralPath $quartus)){throw 'Quartus 17.1 is unavailable'}
if(Test-Path -LiteralPath 'D:\EDA-work\licenses\quartus17_local.dat'){
    $env:ALTERAD_LICENSE_FILE='D:\EDA-work\licenses\quartus17_local.dat'
}
$started=Get-Date
Push-Location $root
try {
    & $quartus --flow compile traffic_smart_vga *> logs/vga_v5_full_compile.log
    if($LASTEXITCODE -ne 0){throw 'VGA V5 compile failed: logs/vga_v5_full_compile.log'}
    $sof=Get-Item -LiteralPath output_files/traffic_smart_vga.sof
    if($sof.LastWriteTime -lt $started.AddSeconds(-2)){throw 'Stale VGA SOF'}
    $timing=Get-Content -LiteralPath output_files/traffic_smart_vga.sta.summary -Raw
    $slacks=[regex]::Matches($timing,'(?m)^Slack\s*:\s*(-?[0-9.]+)')
    if($slacks.Count -lt 1){throw 'Missing TimeQuest slack summary'}
    foreach($slack in $slacks){
        if([double]::Parse($slack.Groups[1].Value,[Globalization.CultureInfo]::InvariantCulture) -lt 0){
            throw 'VGA V5 timing failed: negative setup/hold/pulse-width slack'
        }
    }
    Write-Output "VGA_V5_BUILD_TIMING_PASS $($sof.FullName)"
} finally {Pop-Location}
