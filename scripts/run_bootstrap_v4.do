onerror {quit -f -code 1}
onbreak {quit -f -code 1}
transcript on
set private_ini bootstrap_v4_modelsim.ini
if {![file exists $private_ini]} {file copy D:/1Z_2026EDA/modelsim_ase/modelsim.ini $private_ini}
# The vendor template is read-only. Keep the private copy writable so vmap
# updates this file instead of falling back to the shared modelsim.ini.
file attributes $private_ini -readonly 0
if {![file isdirectory work_bootstrap_v4]} {vlib work_bootstrap_v4}
vmap -modelsimini $private_ini work_bootstrap_v4 work_bootstrap_v4
vlog -modelsimini $private_ini -work work_bootstrap_v4 rtl/smart_forecast_bootstrap_v4.v
vlog -modelsimini $private_ini -work work_bootstrap_v4 -sv tb/smart_forecast_bootstrap_v4_tb.sv
vsim -modelsimini $private_ini -wlf waves/smart_forecast_bootstrap_v4_tb.wlf -onfinish exit work_bootstrap_v4.smart_forecast_bootstrap_v4_tb
run -all
quit -f -code 1
