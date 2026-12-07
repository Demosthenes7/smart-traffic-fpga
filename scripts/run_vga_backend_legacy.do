onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![info exists TB]} {error "Set TB"}
set lib vga_backend_legacy_work
if {![file isdirectory $lib]} {vlib $lib}
if {![file isdirectory logs]} {file mkdir logs}
if {![file isdirectory waves]} {file mkdir waves}
vmap $lib $lib
vlog -work $lib rtl/smart_support.v rtl/smart_flow_predictor.v rtl/smart_flow_predictor_v3.v rtl/smart_forecast_bootstrap_v4.v rtl/smart_green_mpc.v rtl/smart_traffic_core.v rtl/vga_queue_stats.v rtl/traffic_smart.v
vlog -sv -work $lib tb/smart_support_tb.sv tb/smart_traffic_core_tb.sv tb/traffic_smart_board_tb.sv
vsim -wlf waves/vga_backend_legacy_$TB.wlf -onfinish exit $lib.$TB
run -all
quit -f -code 1
