`default_nettype none

// Integrated clock gate (latch + AND).
module clock_gate (
    input  wire clk,
    input  wire en,
    output wire gclk
);
`ifdef SIM
  reg en_l;
  always @* if (!clk) en_l = en;
  assign gclk = clk & en_l;
`else
  gf180mcu_fd_sc_mcu7t5v0__icgtp_1 icg (
      .CLK(clk),
      .E  (en),
      .TE (1'b0),
      .Q  (gclk)
  );
`endif
endmodule
