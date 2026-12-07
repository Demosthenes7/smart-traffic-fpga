$ErrorActionPreference = "Stop"
Set-Location "D:\EDA-work\traffic_smart_vga_1400p_fe_ag"
$VLIB = "D:\1Z_2026EDA\modelsim_ase\win32aloem\vlib.exe"
$VLOG = "D:\1Z_2026EDA\modelsim_ase\win32aloem\vlog.exe"
$VSIM = "D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe"

if (Test-Path "work") { Remove-Item -Recurse -Force "work" }
& $VLIB work | Out-Null

Write-Host "=== Compiling 1400p Frontend RTL & All 3 Testbenches ==="
& $VLOG -sv rtl/vga_video.v rtl/traffic_scene.v rtl/traffic_smart_vga.v tb/vga_video_1400p_tb.sv tb/traffic_vga_cdc_tb.sv tb/traffic_scene_1400p_tb.sv
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "=== 1/3 Running vga_video_1400p_tb ==="
& $VSIM -c -do "run -all; quit -f" work.vga_video_1400p_tb
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "=== 2/3 Running traffic_vga_cdc_tb ==="
& $VSIM -c -do "run -all; quit -f" work.traffic_vga_cdc_tb
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "=== 3/3 Running traffic_scene_1400p_tb ==="
& $VSIM -c -do "run -all; quit -f" work.traffic_scene_1400p_tb
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "=== Converting 6 PPM frames to PNG ==="
python -c "import glob; from PIL import Image; [Image.open(p).save(p[:-4]+'.png') for p in sorted(glob.glob('evidence/1400p/*.ppm'))]; print('Converted:', sorted(glob.glob('evidence/1400p/*.png')))"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "=== ALL 3 TESTBENCHES PASSED & 6 PNGS UPDATED ==="
