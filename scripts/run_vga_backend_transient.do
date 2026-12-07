onerror {quit -f -code 1}
onbreak {}
set lib vga_backend_transient_work
if {![file isdirectory $lib]} {vlib $lib}
vmap $lib $lib
vlog -work $lib +define+TRAFFIC_VGA rtl/smart_support.v rtl/smart_traffic_core.v rtl/vga_queue_stats.v rtl/traffic_smart.v
vlog -work $lib -sv tb/vga_backend_transient_tb.sv
vsim -onfinish stop $lib.vga_backend_transient_tb
run -all
if {[examine -radix binary sim:/vga_backend_transient_tb/completed] eq "1"} {quit -f -code 0}
quit -f -code 1
