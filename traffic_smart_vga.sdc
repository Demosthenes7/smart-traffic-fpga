create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_pll_clocks
# TimeQuest has already resolved the actual C counter location when deriving clocks.
set pixel_clock [get_clocks {*~PLL_OUTPUT_COUNTER|divclk}]
set pixel_clock_pin [get_clock_info -targets $pixel_clock]
if {[llength $pixel_clock_pin] != 1} {
    error "Expected a single pixel PLL output counter for VGA_CLK"
}
create_generated_clock -name VGA_DAC_CLOCK -source $pixel_clock_pin -divide_by 1 [get_ports {VGA_CLK}]
derive_clock_uncertainty

# Bundled-data handshake: the producer holds all bits until the next frame;
# the ack traverses two pixel registers before the held bus is consumed.
set_false_path -from [get_registers {*held_status* *held_auxiliary*}] -to [get_registers {*frame_status* *frame_auxiliary*}]
# Return counters/occupancy are captured before request traverses two stages.
set_false_path -from [get_registers {*feedback_held*}] -to [get_registers {*previous_ew* *previous_ns* *previous_ped* *feedback_epoch* *clearance_busy_50* *departed_ew_50* *departed_ns_50* *ped_served_50* *feedback_valid*}]
# Only the first stage samples an asynchronous toggle. The second stage
# and all ordinary datapaths remain timed; these are not clock-wide cuts.
set_false_path -from [get_registers {request}] -to [get_registers {request_sync[0]}]
set_false_path -from [get_registers {ack}] -to [get_registers {ack_sync[0]}]

set_false_path -from [get_ports {SW[*] KEY[*]}]
set_false_path -to [get_ports {LEDR[*] HEX0[*] HEX1[*] HEX2[*] HEX3[*] HEX4[*] HEX5[*]}]

# The DAC samples RGB and blanking on the forwarded rising edge. Budget
# 2 ns of setup and 3 ns of hold, including margin beyond the DAC specs.
set dac_inputs [get_ports {VGA_R[*] VGA_G[*] VGA_B[*] VGA_BLANK_N}]
set_output_delay -clock [get_clocks {VGA_DAC_CLOCK}] -max 2.000 $dac_inputs
set_output_delay -clock [get_clocks {VGA_DAC_CLOCK}] -min -3.000 $dac_inputs

# H/V sync go straight to the VGA connector. SYNC_N is a constant.
set_false_path -to [get_ports {VGA_HS VGA_VS VGA_SYNC_N}]
