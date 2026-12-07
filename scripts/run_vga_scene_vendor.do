onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory scene_vendor_work]} {vlib scene_vendor_work}
vmap scene_vendor_work scene_vendor_work
vlog -work scene_vendor_work rtl/smart_support.v rtl/smart_traffic_core.v rtl/vga_video.v
vlog -work scene_vendor_work +define+FPGA_SYNTHESIS rtl/traffic_scene.v
vlog -sv -work scene_vendor_work tb/traffic_scene_tb.sv
vsim -L altera_mf_ver -onfinish exit scene_vendor_work.traffic_scene_tb +VENDOR_DUMP
run -all
quit -f -code 1
