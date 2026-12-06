$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$vsim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe'
$results=@()
Push-Location -LiteralPath $build
try {
    foreach($mode in @(0,1,2)) {
        $log=Join-Path $build "logs\policy_validation_mode$mode.log"
        $options="-gAI_PREDICTION_MODE=$mode +INPUT=ai/data/policy_validation_traces.txt +METRICS=logs/policy_validation_mode$mode.csv +TRACE=logs/policy_validation_trace$mode.csv"
        & $vsim -c -wlf waves/smart_ai_comparison_tb.wlf -l $log -do "set TB smart_ai_comparison_tb; set SIM_OPTIONS [list $options]; do scripts/run_tb.do"
        if($LASTEXITCODE -ne 0 -or -not (Select-String -LiteralPath $log -SimpleMatch 'SMART_AI_COMPARISON_PASS' -Quiet)){throw "Policy validation failed for mode $mode"}
        $results += [pscustomobject]@{Mode=$mode;ExitCode=0;Log=$log}
    }
    $results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $build 'logs/policy_validation_runs.json') -Encoding utf8
} finally {
    Pop-Location
    Get-ChildItem -LiteralPath (Join-Path $build 'logs') -File | Copy-Item -Destination (Join-Path $source 'logs') -Force
}
