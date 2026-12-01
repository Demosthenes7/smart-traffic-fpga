onerror {quit -f -code 1}
onbreak {quit -f -code 1}
transcript on
if {![file isdirectory work]} {vlib work}
vmap work work
vlog -work work rtl/smart_support.v rtl/smart_traffic_core.v rtl/traffic_smart.v
vlog -work work -sv tb/smart_support_tb.sv tb/smart_traffic_core_tb.sv tb/traffic_smart_board_tb.sv
vsim -wlf waves/$TB.wlf -onfinish exit -voptargs=+acc work.$TB
log -r /*
run -all
quit -f -code 1
