onerror {quit -f -code 1}
onbreak {}
set lib vga_queue_stats_work
if {![file isdirectory $lib]} {vlib $lib}
vmap $lib $lib
vlog -work $lib rtl/vga_queue_stats.v
vlog -work $lib -sv tb/vga_queue_stats_tb.sv
vsim -onfinish stop $lib.vga_queue_stats_tb
run -all
# Starter may return zero for $fatal under -onfinish exit. Require both
# independent test cases to finish; a stopped fatal leaves at least one low.
if {[examine -radix binary sim:/vga_queue_stats_tb/default_done] eq "1" &&
    [examine -radix binary sim:/vga_queue_stats_tb/param_done] eq "1"} {
    quit -f -code 0
}
quit -f -code 1
