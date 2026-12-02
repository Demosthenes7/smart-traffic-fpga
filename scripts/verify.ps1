$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$vsim='D:\intelFPGA\17.1\modelsim_ase\win32aloem\vsim.exe'
$tests=@('smart_support_tb','smart_traffic_core_tb','traffic_smart_board_tb')
$results=@()
Push-Location -LiteralPath $build
try {
    foreach($tb in $tests){
        $log=Join-Path $build "logs\$tb.log"
        & $vsim -c -wlf "waves/$tb.wlf" -l $log -do "set TB $tb; do scripts/run_tb.do"
        $code=$LASTEXITCODE
        $pass=Select-String -LiteralPath $log -Pattern '(SMART_SUPPORT_PASS|SMART_TRAFFIC_CORE_PASS|TRAFFIC_SMART_BOARD_PASS)' | Select-Object -Last 1
        if($code -ne 0 -or -not $pass){throw "Self-check failed: $tb exit=$code; see $log"}
        $results += [pscustomobject]@{TestBench=$tb;ExitCode=$code;PassLine=$pass.Line;Log=$log}
    }
    $results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $build 'logs\simulation_results.json') -Encoding utf8
    Write-Output 'TRAFFIC_SMART_ALL_SIMULATIONS_PASS'
} finally {
    Pop-Location
    if($source -ne $build){Get-ChildItem -LiteralPath (Join-Path $build 'logs') -File | Copy-Item -Destination (Join-Path $source 'logs') -Force}
}
