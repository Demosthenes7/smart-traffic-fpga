// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_three_d4_l64(input wire signed [15:0] features [0:36], output wire [1:0] expert);
assign expert = (($signed(features[18]) <= 16'sd1) ? (($signed(features[7]) <= 16'sd0) ? (($signed(features[24]) <= -16'sd1) ? (($signed(features[33]) <= 16'sd1) ? 2'd2 : 2'd0) : (($signed(features[4]) <= 16'sd3) ? 2'd0 : 2'd1)) : (($signed(features[33]) <= -16'sd1) ? 2'd2 : 2'd0)) : (($signed(features[31]) <= 16'sd10) ? (($signed(features[23]) <= -16'sd7) ? (($signed(features[6]) <= 16'sd13) ? 2'd0 : 2'd1) : (($signed(features[6]) <= 16'sd31) ? 2'd2 : 2'd1)) : (($signed(features[0]) <= 16'sd1) ? (($signed(features[28]) <= 16'sd7) ? 2'd0 : 2'd1) : 2'd0)));
endmodule
