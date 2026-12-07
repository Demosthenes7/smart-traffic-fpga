param([string]$ModelSim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
function Invoke-Case([string]$DoFile,[string]$LogFile,[string]$Token){
    & $ModelSim -c -l $LogFile -do "do $DoFile" *> ($LogFile+'.console.txt')
    $code=$LASTEXITCODE
    $log=Get-Content -LiteralPath $LogFile -Raw
    if($code -ne 0 -or $log -notmatch [regex]::Escape($Token) -or
       $log -match '\*\* (Fatal|Error):|Errors:\s*[1-9]'){
        throw "Verification failed: $LogFile (process $code)"
    }
    ($log -split "`r?`n" | Where-Object {$_ -match [regex]::Escape($Token)}) | Write-Output
}
Push-Location $root
try {
    if(-not(Test-Path -LiteralPath modelsim.ini)){
        & (Join-Path (Split-Path $ModelSim) 'vmap.exe') -c
        if($LASTEXITCODE -ne 0){throw 'Failed to create local ModelSim library configuration'}
    }
    & (Join-Path $PSScriptRoot 'verify_vga_v5_integration.ps1') -ModelSim $ModelSim
    Invoke-Case 'scripts/run_vga_board_control.do' 'logs/vga_board_control.log' 'VGA_BOARD_CONTROL_PASS'
    Invoke-Case 'scripts/run_vga_v5_video.do' 'logs/vga_v5_video.log' 'VGA_VIDEO_PASS'
    Invoke-Case 'scripts/run_scene_motion.do' 'logs/scene_motion.log' 'TRAFFIC_SCENE_MOTION_PASS'
    & python scripts/render_scene_motion.py
    if($LASTEXITCODE -ne 0){throw 'RTL pixel conversion failed'}
    Invoke-Case 'scripts/run_vga_scene_smoke.do' 'logs/vga_v5_scene_smoke.log' 'TRAFFIC_SCENE_PASS'
    Invoke-Case 'scripts/run_vga_scene_vendor.do' 'logs/vga_v5_scene_vendor.log' 'TRAFFIC_SCENE_PASS'
    & python -c "from PIL import Image; a=Image.open('evidence/revision_20261207_175328/motion/scene_smoke.ppm').convert('RGB'); b=Image.open('evidence/revision_20261207_175328/motion/scene_smoke_vendor.ppm').convert('RGB'); assert a.size==b.size and a.tobytes()==b.tobytes(); print('VGA_V5_ROM_PIXELS_PASS pixels=307200')"
    if($LASTEXITCODE -ne 0){throw 'Vendor ROM pixel comparison failed'}
    Write-Output 'VGA_V5_ALL_SOFTWARE_CHECKS_PASS'
} finally {Pop-Location}
