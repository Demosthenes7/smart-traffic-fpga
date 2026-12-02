project_open traffic_smart_vga
create_timing_netlist
read_sdc
update_timing_netlist
report_timing -setup -npaths 10 -detail full_path -file evidence/vga-setup-paths.txt
report_ucp -file evidence/vga-unconstrained.txt
report_clock_transfers -file evidence/vga-clock-transfers.txt
delete_timing_netlist
project_close
