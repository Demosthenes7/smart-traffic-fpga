$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$quartus='D:\intelFPGA\17.1\quartus\bin64\quartus_sh.exe'
if(-not(Test-Path $quartus)){$quartus='D:\1Z_2026EDA\quartus\bin64\quartus_sh.exe'}
if(-not(Test-Path $quartus)){throw 'Set the Quartus 17.1 path in scripts/build_vga.ps1'}
if(Test-Path 'D:\EDA-work\licenses\quartus17_local.dat'){
    $env:ALTERAD_LICENSE_FILE='D:\EDA-work\licenses\quartus17_local.dat'
}
$started=Get-Date
Push-Location $build
try {
    & $quartus --flow compile traffic_smart_vga *> logs/vga_full_compile.log
    if($LASTEXITCODE -ne 0){throw 'VGA compile failed; inspect logs/vga_full_compile.log'}
    $sof=Get-Item output_files/traffic_smart_vga.sof
    if($sof.LastWriteTime -lt $started.AddSeconds(-2)){throw 'Stale VGA SOF'}
    Write-Output "VGA_BUILD_PASS $($sof.FullName)"
}finally{Pop-Location}
