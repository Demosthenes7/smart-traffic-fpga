# VGA V5 uses the current 69+32/36-bit interfaces and object lifecycle tests.
param([string]$ModelSim='D:\1Z_2026EDA\modelsim_ase\win32aloem\vsim.exe')
& (Join-Path $PSScriptRoot 'verify_vga_v5.ps1') -ModelSim $ModelSim
