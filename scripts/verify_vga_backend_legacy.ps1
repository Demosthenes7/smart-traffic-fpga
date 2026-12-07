param([string]$ModelSim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Push-Location $root
try {
    $cases=@{smart_support_tb='SMART_SUPPORT_PASS';smart_traffic_core_tb='SMART_TRAFFIC_CORE_PASS';traffic_smart_board_tb='TRAFFIC_SMART_BOARD_PASS'}
    foreach($case in @('smart_support_tb','smart_traffic_core_tb','traffic_smart_board_tb')){
        $log="logs/vga_backend_legacy_$case.log"
        & $ModelSim -c -l $log -do "set TB $case; do scripts/run_vga_backend_legacy.do" *> ($log+'.console.txt')
        $code=$LASTEXITCODE
        $content=Get-Content -LiteralPath $log -Raw
        if($code -ne 0 -or $content -notmatch $cases[$case] -or $content -match '\*\* (Fatal|Error):|Errors:\s*[1-9]'){
            throw "Original unchanged test failed: $case exit=$code; inspect $log"
        }
        ($content -split "`r?`n" | Where-Object {$_ -match $cases[$case]}) | Write-Output
    }
    Write-Output 'VGA_BACKEND_FROZEN_V4_REGRESSION_PASS'
} finally {Pop-Location}
