$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$vsimPath = 'D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe'
if (-not (Test-Path -LiteralPath $vsimPath)) {
    $vsimPath = 'D:\intelFPGA\17.1\modelsim_ase\win32aloem\vsim.exe'
}
Push-Location $projectRoot
try {
    & $vsimPath -c -l logs/vga_board_control.log -do 'do scripts/run_vga_board_control.do'
    if ($LASTEXITCODE -ne 0 -or -not (Select-String -LiteralPath logs/vga_board_control.log -Pattern 'VGA_BOARD_CONTROL_PASS' -Quiet)) {
        throw 'VGA board control/statistics simulation failed'
    }
    Write-Output 'VGA_BOARD_CONTROL_SIMULATION_PASS'
} finally {
    Pop-Location
}
