create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_clock_uncertainty
# Only asynchronous human inputs are cut. Synchronizer downstream logic is timed.
set_false_path -from [get_ports {SW[*] KEY[*]}]
# Human-visible static displays have no external synchronous capture requirement.
set_false_path -to [get_ports {LEDR[*] HEX0[*] HEX1[*] HEX2[*] HEX3[*] HEX4[*] HEX5[*]}]
