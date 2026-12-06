// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_no_nn_d4_l64(input wire signed [15:0] features [0:24], output wire [1:0] expert);
assign expert = (($signed(features[24]) <= -16'sd8) ? (($signed(features[21]) <= -16'sd2) ? 2'd0 : (($signed(features[19]) <= 16'sd2) ? 2'd1 : 2'd0)) : (($signed(features[23]) <= -16'sd3) ? (($signed(features[5]) <= -16'sd1) ? (($signed(features[19]) <= 16'sd10) ? 2'd1 : 2'd0) : (($signed(features[5]) <= 16'sd2) ? 2'd0 : 2'd1)) : (($signed(features[17]) <= 16'sd11) ? (($signed(features[14]) <= 16'sd0) ? 2'd1 : 2'd0) : (($signed(features[2]) <= 16'sd29) ? 2'd1 : 2'd0))));
endmodule
