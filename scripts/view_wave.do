view wave
add wave -noupdate -group Controller -radix unsigned /smart_traffic_core_tb/dut/stage
add wave -noupdate -group Controller -radix unsigned /smart_traffic_core_tb/dut/phase_id
add wave -noupdate -group Controller -radix unsigned /smart_traffic_core_tb/dut/service_level
add wave -noupdate -group Controller -radix unsigned /smart_traffic_core_tb/dut/active_plan
add wave -noupdate -group Controller -radix unsigned /smart_traffic_core_tb/dut/countdown
add wave -noupdate -group Requests -radix binary /smart_traffic_core_tb/dut/pending_priority
add wave -noupdate -group Requests -radix binary /smart_traffic_core_tb/dut/pending_ped
add wave -noupdate -group Lamps -radix binary /smart_traffic_core_tb/dut/veh_red
add wave -noupdate -group Lamps -radix binary /smart_traffic_core_tb/dut/veh_yellow
add wave -noupdate -group Lamps -radix binary /smart_traffic_core_tb/dut/veh_green
add wave -noupdate -group Lamps -radix binary /smart_traffic_core_tb/dut/ped_green
configure wave -namecolwidth 240
configure wave -valuecolwidth 70
update
wave zoom range 0ns 8000ns
