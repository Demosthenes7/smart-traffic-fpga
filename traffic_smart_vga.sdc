create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_pll_clocks
# TimeQuest resolves the actual C counter locations when deriving PLL clocks.
# outclk_0 (general[0]) = 101 MHz internal pixel_clk; outclk_1 (general[1]) = 101 MHz (-619 ps) VGA_CLK.
set dac_pll_clock [get_clocks {*general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]
set dac_pll_pin [get_clock_info -targets $dac_pll_clock]
if {[llength $dac_pll_pin] != 1} {
    error "Expected a single pixel PLL outclk_1 counter for VGA_CLK"
}
create_generated_clock -name VGA_DAC_CLOCK -source $dac_pll_pin -divide_by 1 [get_ports {VGA_CLK}]
derive_clock_uncertainty

# Atomic 133-bit VBLANK bundled-data handshake across CLOCK_50 -> pixel_clk:
# held_snapshot is completely stable before ack traverses 2 pixel_clk sync FFs.
set_false_path -from [get_registers {*u_fe|held_snapshot*}] -to [get_registers {*u_fe|frame_snapshot*}]
# First stage of 2-FF asynchronous toggle synchronizers only (2nd stage & all datapaths stay timed).
set_false_path -from [get_registers {*u_fe|request}] -to [get_registers {*u_fe|request_sync[0]}]
set_false_path -from [get_registers {*u_fe|ack}] -to [get_registers {*u_fe|ack_sync[0]}]

set_false_path -from [get_ports {SW[*] KEY[*]}]
set_false_path -to [get_ports {LEDR[*] HEX0[*] HEX1[*] HEX2[*] HEX3[*] HEX4[*] HEX5[*]}]

# ADV7123 DAC samples RGB and BLANK_N on the forwarded rising VGA_CLK edge.
set dac_inputs [get_ports {VGA_R[*] VGA_G[*] VGA_B[*] VGA_BLANK_N}]
set_output_delay -clock [get_clocks {VGA_DAC_CLOCK}] -max 2.000 $dac_inputs
set_output_delay -clock [get_clocks {VGA_DAC_CLOCK}] -min -3.000 $dac_inputs

# H/V sync go straight to the VGA connector. SYNC_N is a constant.
set_false_path -to [get_ports {VGA_HS VGA_VS VGA_SYNC_N}]
