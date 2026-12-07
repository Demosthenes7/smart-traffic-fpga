onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory scene_smoke_work]} {vlib scene_smoke_work}
vmap scene_smoke_work scene_smoke_work
vlog -work scene_smoke_work rtl/smart_support.v rtl/smart_traffic_core.v rtl/traffic_scene.v rtl/vga_video.v
vlog -sv -work scene_smoke_work tb/traffic_scene_tb.sv tb/vga_video_tb.sv
vsim -onfinish exit scene_smoke_work.traffic_scene_tb
run -all
quit -f -code 1
