// Isolated prototype; integer features, one expert index, no traffic state mutation.
module gate_no_nn_d3_l128(input wire signed [15:0] features [0:24], output wire [1:0] expert);
assign expert = (($signed(features[24]) <= -16'sd8) ? 2'd1 : (($signed(features[23]) <= -16'sd3) ? (($signed(features[5]) <= -16'sd1) ? 2'd1 : 2'd0) : (($signed(features[17]) <= 16'sd11) ? 2'd0 : 2'd1)));
endmodule
