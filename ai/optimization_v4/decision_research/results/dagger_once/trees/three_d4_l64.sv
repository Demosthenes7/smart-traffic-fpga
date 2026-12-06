// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_three_d4_l64(input wire signed [15:0] features [0:36], output wire [1:0] expert);
assign expert = (($signed(features[18]) <= 16'sd1) ? (($signed(features[23]) <= 16'sd0) ? (($signed(features[33]) <= -16'sd1) ? (($signed(features[22]) <= -16'sd1) ? 2'd0 : 2'd2) : (($signed(features[30]) <= 16'sd0) ? 2'd1 : 2'd0)) : (($signed(features[4]) <= 16'sd1) ? (($signed(features[10]) <= 16'sd0) ? 2'd2 : 2'd0) : (($signed(features[4]) <= 16'sd3) ? 2'd0 : 2'd1))) : (($signed(features[31]) <= 16'sd11) ? (($signed(features[3]) <= 16'sd29) ? (($signed(features[2]) <= 16'sd37) ? 2'd2 : 2'd0) : (($signed(features[25]) <= 16'sd3) ? 2'd1 : 2'd2)) : (($signed(features[34]) <= 16'sd0) ? 2'd1 : 2'd2)));
endmodule
