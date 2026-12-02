# DE1-SoC User Manual, section 3.6.6, Table 3-16.
foreach {port pin} {
    VGA_R[0] A13  VGA_R[1] C13  VGA_R[2] E13  VGA_R[3] B12
    VGA_R[4] C12  VGA_R[5] D12  VGA_R[6] E12  VGA_R[7] F13
    VGA_G[0] J9   VGA_G[1] J10  VGA_G[2] H12  VGA_G[3] G10
    VGA_G[4] G11  VGA_G[5] G12  VGA_G[6] F11  VGA_G[7] E11
    VGA_B[0] B13  VGA_B[1] G13  VGA_B[2] H13  VGA_B[3] F14
    VGA_B[4] H14  VGA_B[5] F15  VGA_B[6] G15  VGA_B[7] J14
    VGA_CLK A11   VGA_BLANK_N F10
    VGA_HS B11    VGA_VS D11   VGA_SYNC_N C10
} {
    set_location_assignment PIN_${pin} -to $port
    set_instance_assignment -name IO_STANDARD {3.3-V LVTTL} -to $port
    set_instance_assignment -name CURRENT_STRENGTH_NEW 8MA -to $port
    set_instance_assignment -name SLEW_RATE [expr {$port eq "VGA_CLK" ? 1 : 0}] -to $port
}
