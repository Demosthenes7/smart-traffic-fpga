$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
& (Join-Path $PSScriptRoot 'prepare.ps1')
$build='D:\EDA-work\traffic_smart'
$env:QUARTUS_ROOTDIR='D:\1Z_2026EDA\quartus'
$env:ALTERAD_LICENSE_FILE='D:\EDA-work\licenses\quartus17_local.dat'
$started=Get-Date
Push-Location -LiteralPath $build
try {
    & "$env:QUARTUS_ROOTDIR\bin64\quartus_sh.exe" --flow compile traffic_smart 2>&1 | Tee-Object -FilePath (Join-Path $build 'logs\full_compile.log')
    if($LASTEXITCODE -ne 0){throw 'Quartus full compilation failed.'}
    $sof=Get-Item -LiteralPath (Join-Path $build 'output_files\traffic_smart.sof')
    if($sof.LastWriteTime -lt $started.AddSeconds(-2)){throw 'Stale SOF detected'}
    if(-not (Select-String -LiteralPath (Join-Path $build 'logs\full_compile.log') -SimpleMatch 'Full Compilation was successful' -Quiet)){throw 'Missing compilation success marker'}
    [pscustomobject]@{Project='traffic_smart';ExitCode=0;SOF=$sof.FullName;Bytes=$sof.Length;Finished=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $build 'logs\compile_result.json') -Encoding utf8
    if($source -ne $build) {
        $outputs=Join-Path $source 'output_files'
        New-Item -ItemType Directory -Path $outputs -Force | Out-Null
        Get-ChildItem -LiteralPath (Join-Path $build 'output_files') -File | Where-Object {$_.Extension -in @('.sof','.rpt','.summary')} | Copy-Item -Destination $outputs -Force
    }
    Write-Output 'TRAFFIC_SMART_FULL_COMPILE_PASS'
} finally {
    Pop-Location
    if($source -ne $build){Get-ChildItem -LiteralPath (Join-Path $build 'logs') -File | Copy-Item -Destination (Join-Path $source 'logs') -Force}
}
