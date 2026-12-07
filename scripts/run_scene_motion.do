onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory motion_work]} {vlib motion_work}
vmap motion_work motion_work
vlog -work motion_work rtl/traffic_scene.v
vlog -sv -work motion_work tb/traffic_scene_motion_tb.sv
if {[info exists NO_RASTER]} {
    vsim -onfinish exit motion_work.traffic_scene_motion_tb +NO_RASTER
} elseif {[info exists UI_ONLY]} {
    vsim -onfinish exit motion_work.traffic_scene_motion_tb +UI_ONLY
} elseif {[info exists TAIL_ONLY]} {
    vsim -onfinish exit motion_work.traffic_scene_motion_tb +TAIL_ONLY
} else {
    vsim -onfinish exit motion_work.traffic_scene_motion_tb
}
run -all
quit -f -code 1
