param([string]$ModelSim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if(-not(Test-Path -LiteralPath $ModelSim)){throw 'ModelSim 10.5b executable is unavailable'}
function Invoke-VgaCase([string]$DoFile,[string]$LogFile,[string]$PassToken){
    & $ModelSim -c -l $LogFile -do "do $DoFile" *> ($LogFile+'.console.txt')
    $toolExit=$LASTEXITCODE
    if(-not(Test-Path -LiteralPath $LogFile)){throw "Missing simulation log: $LogFile"}
    $content=Get-Content -LiteralPath $LogFile -Raw
    # Starter 10.5b can return zero after a SystemVerilog fatal; inspect the
    # explicit result marker and error records as well as process completion.
    if($toolExit -ne 0 -or $content -notmatch [regex]::Escape($PassToken) -or
       $content -match '\*\* (Fatal|Error):|Errors:\s*[1-9]'){
        throw "VGA V5 verification failed: $LogFile (process $toolExit)"
    }
    ($content -split "`r?`n" | Where-Object {$_ -match [regex]::Escape($PassToken)}) | Write-Output
}
Push-Location $root
try {
    Invoke-VgaCase 'scripts/run_vga_v5_cdc.do' 'logs/vga_v5_cdc.log' 'VGA_V5_CDC_PASS'
    Invoke-VgaCase 'scripts/run_vga_control.do' 'logs/vga_control_revision.log' 'VGA_CONTROL_PASS'
    Invoke-VgaCase 'scripts/run_vga_v5_integration.do' 'logs/vga_v5_integration.log' 'VGA_V5_INTEGRATION_PASS'
    Invoke-VgaCase 'scripts/run_vga_v5_demo.do' 'logs/vga_v5_demo.log' 'VGA_V5_DEMO_PASS'
    Write-Output 'VGA_V5_INTEGRATION_SUITE_PASS'
} finally {Pop-Location}
