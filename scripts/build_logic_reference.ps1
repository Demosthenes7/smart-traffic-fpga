$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$build='D:\EDA-work\traffic_smart_logic_reference'
New-Item -ItemType Directory -Path $build,(Join-Path $build 'rtl'),(Join-Path $build 'ai/model'),(Join-Path $build 'logs') -Force | Out-Null
Get-ChildItem -LiteralPath (Join-Path $source 'rtl') -Filter '*.v' -File | Copy-Item -Destination (Join-Path $build 'rtl') -Force
Get-ChildItem -LiteralPath (Join-Path $source 'ai/model') -Filter '*.hex' -File | Copy-Item -Destination (Join-Path $build 'ai/model') -Force
Get-ChildItem -LiteralPath $source -File | Where-Object {$_.Extension -in @('.qpf','.qsf','.sdc','.tcl')} | Copy-Item -Destination $build -Force
Add-Content -LiteralPath (Join-Path $build 'traffic_smart.qsf') -Value 'set_parameter -name ENABLE_AI 0'
$env:QUARTUS_ROOTDIR='D:\1Z_2026EDA\quartus'
$env:ALTERAD_LICENSE_FILE='D:\EDA-work\licenses\quartus17_local.dat'
$started=Get-Date
Push-Location -LiteralPath $build
try {
    & "$env:QUARTUS_ROOTDIR\bin64\quartus_sh.exe" --flow compile traffic_smart 2>&1 | Tee-Object -FilePath 'logs/full_compile.log'
    if($LASTEXITCODE -ne 0){throw 'Logic-reference compilation failed'}
    $sof=Get-Item -LiteralPath 'output_files/traffic_smart.sof'
    if($sof.LastWriteTime -lt $started.AddSeconds(-2)){throw 'Logic-reference SOF is stale'}
    $target=Join-Path $source 'ai/results/logic_reference'
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Get-ChildItem -LiteralPath 'output_files' -File | Where-Object {$_.Extension -in @('.sof','.rpt','.summary')} | Copy-Item -Destination $target -Force
    Copy-Item -LiteralPath 'logs/full_compile.log' -Destination $target -Force
    [pscustomobject]@{ENABLE_AI=0;ExitCode=0;Bytes=$sof.Length;Finished=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $target 'build.json') -Encoding utf8
    Write-Output 'TRAFFIC_SMART_LOGIC_REFERENCE_COMPILE_PASS'
} finally {Pop-Location}
