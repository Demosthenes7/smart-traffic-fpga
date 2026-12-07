onerror {quit -f -code 1}
onbreak {quit -f -code 1}
if {![file isdirectory work_vga_board_control]} {vlib work_vga_board_control}
vlog -work work_vga_board_control rtl/smart_support.v rtl/vga_board_control.v
vlog -sv -work work_vga_board_control tb/vga_board_control_tb.sv
vsim -onfinish exit work_vga_board_control.vga_board_control_tb
run -all
quit -f -code 1
