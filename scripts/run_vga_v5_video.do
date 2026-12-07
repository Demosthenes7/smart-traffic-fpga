onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory vga_v5_timing_work]} {vlib vga_v5_timing_work}
vlog -work vga_v5_timing_work rtl/vga_video.v
vlog -sv -work vga_v5_timing_work tb/vga_video_tb.sv
vsim -onfinish exit vga_v5_timing_work.vga_video_tb
run -all
quit -f -code 1
