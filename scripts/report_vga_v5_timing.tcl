load_package report
project_open traffic_smart_vga
create_timing_netlist -model slow
read_sdc
update_timing_netlist
report_timing -setup -npaths 12 -detail full_path -file evidence/revision_20261207_175328/vga_v5_setup_paths.txt
report_timing -hold -npaths 6 -detail full_path -file evidence/revision_20261207_175328/vga_v5_hold_paths.txt
report_clock_fmax_summary -file evidence/revision_20261207_175328/vga_v5_fmax.txt
report_ucp -file evidence/revision_20261207_175328/vga_v5_unconstrained.txt
project_close
