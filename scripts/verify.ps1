$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if(Test-Path -LiteralPath (Join-Path $source 'ai/optimization_v4/FINAL_SELECTION.json')) {
    & (Join-Path $PSScriptRoot 'verify_v4.ps1')
    exit $LASTEXITCODE
}
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$vsim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe'
$tests=@('smart_support_tb','smart_traffic_core_tb','smart_ai_contract_tb','smart_ai_policy_boundary_tb','smart_mpc_integration_tb','smart_green_mpc_tb','smart_flow_predictor_v3_tb','traffic_smart_board_tb','smart_ai_v3_comparison_tb')
$markers=@{smart_support_tb='SMART_SUPPORT_PASS';smart_traffic_core_tb='SMART_TRAFFIC_CORE_PASS';smart_ai_contract_tb='SMART_AI_CONTRACT_PASS';smart_ai_policy_boundary_tb='SMART_AI_POLICY_BOUNDARY_PASS';smart_mpc_integration_tb='SMART_MPC_INTEGRATION_PASS';smart_green_mpc_tb='SMART_GREEN_MPC_PASS';smart_flow_predictor_v3_tb='SMART_FLOW_PREDICTOR_V3_PASS';traffic_smart_board_tb='TRAFFIC_SMART_BOARD_PASS';smart_ai_v3_comparison_tb='SMART_AI_V3_COMPARISON_PASS'}
$results=@()
Push-Location -LiteralPath $build
try {
    foreach($tb in $tests){
        $log=Join-Path $build "logs\$tb.log"
        if($tb -eq 'smart_ai_v3_comparison_tb') {
            & python.exe 'scripts/parallel_rtl_v3.py' --build $build --workers 8
        } else {
            & $vsim -c -wlf "waves/$tb.wlf" -l $log -do "set TB $tb; do scripts/run_tb.do"
        }
        $code=$LASTEXITCODE
        $pass=Select-String -LiteralPath $log -SimpleMatch $markers[$tb] | Select-Object -Last 1
        if($code -ne 0 -or -not $pass){throw "Self-check failed: $tb exit=$code; see $log"}
        $results += [pscustomobject]@{TestBench=$tb;ExitCode=$code;PassLine=$pass.Line;Log=$log}
    }
    $results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $build 'logs\simulation_results.json') -Encoding utf8
    Write-Output 'TRAFFIC_SMART_ALL_SIMULATIONS_PASS'
} finally {
    Pop-Location
    if($source -ne $build){Get-ChildItem -LiteralPath (Join-Path $build 'logs') -File | Copy-Item -Destination (Join-Path $source 'logs') -Force}
}
