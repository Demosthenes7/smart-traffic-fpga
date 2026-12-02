onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory work]} {vlib work}
vmap work work
vlog rtl/smart_support.v rtl/smart_traffic_core.v rtl/traffic_scene.v rtl/vga_video.v
vlog -sv tb/traffic_scene_tb.sv tb/vga_video_tb.sv
vsim -onfinish exit work.traffic_scene_tb
run -all
quit -f -code 1
