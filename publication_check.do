onerror {quit -f -code 1}
set private_ini publication_modelsim.ini
if {![file exists $private_ini]} {file copy D:/1Z_2026EDA/modelsim_ase/modelsim.ini $private_ini}
file attributes $private_ini -readonly 0
if {![file isdirectory work_publication]} {vlib work_publication}
vmap -modelsimini $private_ini work_publication work_publication
vlog -modelsimini $private_ini -work work_publication rtl/smart_support.v rtl/smart_flow_predictor.v rtl/smart_flow_predictor_v3.v rtl/smart_forecast_bootstrap_v4.v rtl/smart_green_mpc.v rtl/smart_traffic_core.v rtl/traffic_smart.v
vlog -modelsimini $private_ini -work work_publication -sv tb/traffic_smart_board_tb.sv
vsim -modelsimini $private_ini -onfinish stop work_publication.traffic_smart_board_tb
run 100ns
quit -sim
if {![file isdirectory work_publication_vga]} {vlib work_publication_vga}
vmap -modelsimini $private_ini work_publication_vga work_publication_vga
vlog -modelsimini $private_ini -work work_publication_vga +define+TRAFFIC_VGA rtl/smart_support.v rtl/smart_traffic_core.v rtl/traffic_smart.v rtl/traffic_scene.v rtl/vga_video.v rtl/traffic_smart_vga.v
vlog -modelsimini $private_ini -work work_publication_vga -sv tb/traffic_vga_cdc_tb.sv
vsim -modelsimini $private_ini -onfinish exit work_publication_vga.traffic_vga_cdc_tb
run -all
quit -f -code 1
