// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_no_nn_d4_l64(input wire signed [15:0] features [0:24], output wire [1:0] expert);
assign expert = (($signed(features[1]) <= 16'sd0) ? (($signed(features[19]) <= 16'sd0) ? (($signed(features[16]) <= 16'sd10) ? (($signed(features[3]) <= 16'sd32) ? 2'd0 : 2'd1) : (($signed(features[6]) <= 16'sd7) ? 2'd1 : 2'd0)) : (($signed(features[16]) <= 16'sd1) ? 2'd0 : (($signed(features[2]) <= 16'sd21) ? 2'd1 : 2'd0))) : (($signed(features[24]) <= -16'sd2) ? (($signed(features[11]) <= 16'sd16) ? (($signed(features[4]) <= 16'sd10) ? 2'd1 : 2'd0) : (($signed(features[15]) <= 16'sd12) ? 2'd0 : 2'd1)) : (($signed(features[3]) <= 16'sd2) ? (($signed(features[22]) <= 16'sd5) ? 2'd0 : 2'd1) : 2'd1)));
endmodule
