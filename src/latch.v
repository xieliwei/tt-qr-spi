`default_nettype none

// Transparent-high latch, W bits.
module latch #(
    parameter W = 1
) (
    input  wire         en,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
`ifdef SIM
  reg [W-1:0] r;
  always @* if (en) r = d;
  assign q = r;
`else
  genvar i;
  generate
    for (i = 0; i < W; i = i + 1) begin : g_bit
      gf180mcu_fd_sc_mcu7t5v0__latq_1 l (
          .D(d[i]),
          .E(en),
          .Q(q[i])
      );
    end
  endgenerate
`endif
endmodule
