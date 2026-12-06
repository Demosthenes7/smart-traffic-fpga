// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_three_d4_l128(input wire signed [15:0] features [0:36], output wire [1:0] expert);
assign expert = (($signed(features[15]) <= 16'sd1) ? (($signed(features[4]) <= 16'sd2) ? (($signed(features[16]) <= 16'sd0) ? (($signed(features[2]) <= 16'sd14) ? 2'd1 : 2'd0) : (($signed(features[14]) <= 16'sd0) ? 2'd2 : 2'd1)) : (($signed(features[34]) <= -16'sd1) ? 2'd1 : 2'd0)) : (($signed(features[18]) <= 16'sd1) ? (($signed(features[4]) <= 16'sd2) ? (($signed(features[30]) <= 16'sd0) ? 2'd1 : 2'd0) : 2'd1) : (($signed(features[20]) <= 16'sd22) ? (($signed(features[11]) <= 16'sd0) ? 2'd1 : 2'd2) : 2'd0)));
endmodule
