load_package flow
set source_root [file normalize [file join [file dirname [info script]] ..]]
if {[llength $quartus(args)] != 1} {error "Pass a dedicated temporary build directory"}
set build [file normalize [lindex $quartus(args) 0]]
file mkdir $build
project_new [file join $build vga_backend_check] -overwrite
set_global_assignment -name FAMILY "Cyclone V"
set_global_assignment -name DEVICE 5CSEMA5F31C6
set_global_assignment -name TOP_LEVEL_ENTITY traffic_smart
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY [file join $build output_files]
set_global_assignment -name NUM_PARALLEL_PROCESSORS 4
set_global_assignment -name VERILOG_MACRO "TRAFFIC_VGA=1"
set_parameter -name ENABLE_AI 0
set_parameter -name VGA_MODE 1
foreach name {smart_support.v smart_traffic_core.v vga_queue_stats.v traffic_smart.v} {
    set_global_assignment -name VERILOG_FILE [file join $source_root rtl $name]
}
export_assignments
execute_module -tool map
project_close
puts "VGA_BACKEND_SYNTHESIS_PASS $build"
