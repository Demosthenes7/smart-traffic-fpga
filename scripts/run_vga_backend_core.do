onerror {quit -f -code 1}
onbreak {quit -f -code 1}
set lib vga_backend_core_work
if {![file isdirectory $lib]} {vlib $lib}
if {![file isdirectory logs]} {file mkdir logs}
vmap $lib $lib
# Read the clean source directly; no digest or source worktree mutation.
quietly set reference [exec git show be6ab23:rtl/smart_traffic_core.v]
quietly regsub {module smart_traffic_core #} $reference {module smart_traffic_core_frozen #} reference
set fd [open $lib/smart_traffic_core_frozen.v w]
puts $fd $reference
close $fd
vlog -work $lib +define+TRAFFIC_VGA rtl/smart_traffic_core.v $lib/smart_traffic_core_frozen.v
vlog -work $lib -sv tb/vga_backend_core_tb.sv
vsim -onfinish exit $lib.vga_backend_core_tb
run -all
quit -f -code 0
