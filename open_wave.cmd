@echo off
cd /d "D:\EDA-work\traffic_smart"
if not exist "waves\smart_traffic_core_tb.wlf" (echo Run run_sim.cmd first. & pause & exit /b 1)
start "" "D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe" -view "waves\smart_traffic_core_tb.wlf" -do "do scripts/view_wave.do"
