onerror {quit -f -code 1}
onbreak {quit -f -code 1}
set lib vga_v5_integration_work
if {![file isdirectory $lib]} {vlib $lib}
vmap $lib $lib
vlog -work $lib +define+TRAFFIC_VGA rtl/smart_support.v rtl/vga_board_control.v rtl/smart_traffic_core.v rtl/traffic_smart.v rtl/traffic_scene.v rtl/vga_video.v rtl/traffic_smart_vga.v
vlog -work $lib -sv tb/vga_v5_integration_tb.sv
vsim -onfinish exit $lib.vga_v5_integration_tb
run -all
quit -f -code 1
