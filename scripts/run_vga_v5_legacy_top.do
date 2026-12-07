onerror {quit -f -code 1}
onbreak {quit -f -code 1}
set lib vga_v5_legacy_top_work
if {![file isdirectory $lib]} {vlib $lib}
vmap $lib $lib
# Read exactly the original non-VGA source list. No TRAFFIC_VGA define and
# no VGA_MODE override; the existing board test uses the original AI defaults.
set fd [open traffic_smart.qsf r]
set sources {}
while {[gets $fd line]>=0} {
    if {[regexp {^-?set_global_assignment -name VERILOG_FILE (.+)$} $line -> source]} {
        lappend sources $source
    }
}
close $fd
vlog -work $lib {*}$sources
vlog -work $lib -sv tb/traffic_smart_board_tb.sv
vsim -wlf waves/vga_v5_legacy_top.wlf -onfinish exit $lib.traffic_smart_board_tb
run -all
quit -f -code 1
