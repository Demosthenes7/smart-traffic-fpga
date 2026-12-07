$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$vsim='D:\intelFPGA\17.1\modelsim_ase\win32aloem\vsim.exe'
if(-not(Test-Path $vsim)){$vsim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe'}
Push-Location $root
try{
    & $vsim -c -l logs/vga_scene.log -do 'do scripts/run_vga.do'
    if($LASTEXITCODE -ne 0 -or -not(Select-String -Path logs/vga_scene.log -Pattern 'TRAFFIC_SCENE_PASS' -Quiet)) {throw 'Scene test failed'}
    & $vsim -c -l logs/vga_timing.log -do 'onerror {quit -f -code 1}; onbreak {quit -f -code 1}; vsim -onfinish exit work.vga_video_tb; run -all; quit -f -code 1'
    if($LASTEXITCODE -ne 0 -or -not(Select-String -Path logs/vga_timing.log -Pattern 'VGA_VIDEO_PASS' -Quiet)) {throw 'Timing test failed'}
    & $vsim -c -l logs/vga_cdc.log -do 'onerror {quit -f -code 1}; onbreak {quit -f -code 1}; vlog +define+TRAFFIC_VGA rtl/traffic_smart.v rtl/traffic_smart_vga.v; vlog -sv tb/traffic_vga_cdc_tb.sv; vsim -onfinish exit work.traffic_vga_cdc_tb; run -all; quit -f -code 1'
    if($LASTEXITCODE -ne 0 -or -not(Select-String -Path logs/vga_cdc.log -Pattern 'TRAFFIC_VGA_CDC_PASS' -Quiet)) {throw 'CDC test failed'}
    & $vsim -c -l logs/vga_rom.log -do 'vlog +define+FPGA_SYNTHESIS rtl/traffic_scene.v; vsim -L altera_mf_ver -onfinish exit work.traffic_scene_tb; run -all; quit -f -code 1'
    if($LASTEXITCODE -ne 0 -or -not(Select-String -Path logs/vga_rom.log -Pattern 'TRAFFIC_SCENE_PASS' -Quiet)) {throw 'Vendor ROM test failed'}
    & $vsim -c -l logs/vga_anim.log -do 'onerror {quit -f -code 1}; onbreak {quit -f -code 1}; vlog +define+TRAFFIC_VGA rtl/smart_support.v rtl/smart_traffic_core.v rtl/traffic_smart.v rtl/traffic_scene.v; vlog -sv tb/traffic_vga_anim_tb.sv; vsim -onfinish exit work.traffic_vga_anim_tb; run -all; quit -f -code 1'
    if($LASTEXITCODE -ne 0 -or -not(Select-String -Path logs/vga_anim.log -Pattern 'TRAFFIC_VGA_ANIM_PASS' -Quiet)) {throw 'Animation test failed'}
    Write-Output 'VGA_SIMULATIONS_PASS'
}finally{Pop-Location}
