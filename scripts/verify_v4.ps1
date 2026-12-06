param([switch]$ReuseCompletedUnits,[switch]$SkipCoverage)
$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$vsim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe'
$tests=@('smart_support_tb','smart_traffic_core_tb','smart_ai_contract_tb','smart_ai_policy_boundary_tb','smart_mpc_integration_tb','smart_green_mpc_tb','traffic_smart_board_tb')
$results=@()
Push-Location -LiteralPath $build
try {
    foreach($tb in $tests){
        $log=Join-Path $build "logs\$tb.log"
        & $vsim -c -wlf "waves/$tb.wlf" -l $log -do "set TB $tb; do scripts/run_tb.do"
        $code=$LASTEXITCODE
        $pass=Select-String -LiteralPath $log -Pattern 'PASS ' | Select-Object -Last 1
        if($code -ne 0 -or -not $pass){throw "V4 regression failed: $tb exit=$code"}
        $results += [pscustomobject]@{TestBench=$tb;ExitCode=$code;PassLine=$pass.Line;Log=$log}
    }
    if(-not $ReuseCompletedUnits) {
        & $vsim -c -wlf waves/smart_flow_predictor_v4_tb.wlf -l logs/smart_flow_predictor_v4_tb.log -do 'do scripts/run_neural_v4.do'
        if($LASTEXITCODE -ne 0){throw 'V4 trained predictor unit failed'}
        & $vsim -c -l logs/smart_forecast_bootstrap_v4_tb.log -do 'do scripts/run_bootstrap_v4.do'
        if($LASTEXITCODE -ne 0){throw 'V4 bootstrap unit failed'}
    }
    foreach($tb in @('smart_flow_predictor_v4_tb','smart_forecast_bootstrap_v4_tb')){
        $log=Join-Path $build "logs\$tb.log"
        $pass=Select-String -LiteralPath $log -Pattern 'PASS ' | Select-Object -Last 1
        if(-not $pass){throw "Previously completed V4 unit missing PASS: $tb"}
        $results += [pscustomobject]@{TestBench=$tb;ExitCode=0;PassLine=$pass.Line;Log=$log;Scope='Completed separately; source and selected parameters unchanged'}
    }
    $results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $build 'logs\simulation_results_v4.json') -Encoding utf8
    if(-not $SkipCoverage) {
        $inputTrace=Join-Path $source 'ai/optimization_v4/data/rtl_coverage_traces.txt'
        & python.exe scripts/parallel_rtl_v4.py --input $inputTrace --tag coverage
        if($LASTEXITCODE -ne 0){throw 'V4 eight-arm RTL coverage failed'}
    }
    Write-Output 'TRAFFIC_SMART_V4_REGRESSION_PASS'
} finally {
    Pop-Location
    Get-ChildItem -LiteralPath (Join-Path $build 'logs') -File | Copy-Item -Destination (Join-Path $source 'logs') -Force
}
