onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory legacy_animation_work]} {vlib legacy_animation_work}
vmap legacy_animation_work legacy_animation_work
vlog -work legacy_animation_work +define+TRAFFIC_VGA rtl/smart_support.v rtl/smart_traffic_core.v rtl/vga_board_control.v rtl/traffic_smart.v rtl/traffic_scene.v
vlog -sv -work legacy_animation_work tb/traffic_vga_anim_tb.sv
vsim -onfinish exit legacy_animation_work.traffic_vga_anim_tb
run -all
quit -f -code 1
