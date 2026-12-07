param([string]$ModelSim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe',[switch]$SkipLegacy)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
function Invoke-Backend([string]$DoFile,[string]$LogFile,[string]$Pass){
    & $ModelSim -c -l $LogFile -do "do $DoFile" *> ($LogFile+'.console.txt')
    $code=$LASTEXITCODE
    if(-not(Test-Path -LiteralPath $LogFile)){throw "Missing log: $LogFile"}
    $content=Get-Content -LiteralPath $LogFile -Raw
    if($code -ne 0 -or $content -notmatch [regex]::Escape($Pass) -or $content -match '\*\* (Fatal|Error):|Errors:\s*[1-9]'){
        throw "Backend test failed: $LogFile (process $code)"
    }
    ($content -split "`r?`n" | Where-Object {$_ -match [regex]::Escape($Pass)}) | Write-Output
}
Push-Location $root
try {
    New-Item -ItemType Directory -Path logs -Force | Out-Null
    if(-not(Test-Path -LiteralPath modelsim.ini)){
        & (Join-Path (Split-Path $ModelSim) 'vmap.exe') -c
        if($LASTEXITCODE -ne 0){throw 'Cannot create local ModelSim configuration'}
    }
    Invoke-Backend 'scripts/run_vga_queue_stats.do' 'logs/vga_queue_stats.log' 'VGA_QUEUE_STATS_PASS'
    Invoke-Backend 'scripts/run_vga_backend_core.do' 'logs/vga_backend_core.log' 'VGA_BACKEND_CORE_PASS'
    Invoke-Backend 'scripts/run_vga_backend_top.do' 'logs/vga_backend_top.log' 'VGA_BACKEND_TOP_PASS'
    Invoke-Backend 'scripts/run_vga_backend.do' 'logs/vga_backend_night.log' 'VGA_BACKEND_NIGHT_PASS'
    Invoke-Backend 'scripts/run_vga_backend_capacity.do' 'logs/vga_backend_capacity.log' 'VGA_BACKEND_CAPACITY_PASS'
    Invoke-Backend 'scripts/run_vga_backend_transient.do' 'logs/vga_backend_transient.log' 'VGA_BACKEND_TRANSIENT_PASS'
    if(-not $SkipLegacy){& (Join-Path $PSScriptRoot 'verify_vga_backend_legacy.ps1') -ModelSim $ModelSim}
    Write-Output 'VGA_1400P_BACKEND_ALL_MODELSIM_PASS'
} finally {Pop-Location}
