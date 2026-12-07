onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory backend_top_work]} {vlib backend_top_work}
vmap backend_top_work backend_top_work
vlog -work backend_top_work +define+TRAFFIC_VGA rtl/smart_support.v rtl/smart_traffic_core.v rtl/vga_queue_stats.v rtl/traffic_smart.v
vlog -sv -work backend_top_work tb/vga_backend_top_tb.sv
vsim -onfinish exit backend_top_work.vga_backend_top_tb
run -all
quit -f -code 1
