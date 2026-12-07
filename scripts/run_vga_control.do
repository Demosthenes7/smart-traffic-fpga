onerror {quit -f -code 1}
onbreak {quit -f -code 1}
set evidence evidence/revision_20261207_175328
set lib vga_control_work
if {![file isdirectory $lib]} {vlib $lib}
vmap $lib $lib
# Rename only the module identifier in the preserved before-source. The saved
# baseline remains untouched and no digest is calculated.
set fd [open $evidence/before/rtl/smart_traffic_core.v r]
quietly set source [read $fd]
close $fd
regsub {module smart_traffic_core #} $source {module smart_traffic_core_before #} source
set fd [open $evidence/control_before_core.v w]
puts -nonewline $fd $source
close $fd
vlog -work $lib rtl/smart_support.v $evidence/control_before_core.v rtl/smart_traffic_core.v
vlog -sv -work $lib tb/vga_control_tb.sv
vsim -onfinish exit $lib.vga_control_tb
run -all
quit -f -code 0
