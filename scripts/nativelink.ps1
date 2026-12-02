$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
Push-Location -LiteralPath $build
try {
    $log=Join-Path $build 'logs\nativelink.log'
    & 'D:\intelFPGA\17.1\quartus\bin64\quartus_sh.exe' -t 'D:\intelFPGA\17.1\quartus\common\tcl\internal\nativelink\qnativesim.tcl' --rtl_sim --no_gui --no_prompt traffic_smart traffic_smart 2>&1 | Tee-Object -FilePath $log
    if($LASTEXITCODE -ne 0){throw 'NativeLink failed'}
    if(-not (Select-String -LiteralPath $log -SimpleMatch 'TRAFFIC_SMART_BOARD_PASS' -Quiet)){throw 'Actual test bench PASS missing'}
    if(-not (Select-String -LiteralPath $log -SimpleMatch 'NativeLink simulation flow was successful' -Quiet)){throw 'NativeLink success marker missing'}
    Write-Output 'TRAFFIC_SMART_NATIVELINK_PASS'
} finally {Pop-Location;if($source -ne $build){Copy-Item -LiteralPath (Join-Path $build 'logs\nativelink.log') -Destination (Join-Path $source 'logs\nativelink.log') -Force}}
