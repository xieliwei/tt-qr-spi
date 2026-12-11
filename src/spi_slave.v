`default_nettype none

// Samples d one cycle later. keep_hierarchy so this flop is not the same
// cell as rst_q (both sample the shared reset) and opt_merge cannot fold it.
(* keep_hierarchy = 1 *)
module rst_cap (
    input  wire clk,
    input  wire d,
    output reg  q
);
  always @(posedge clk) q <= d;
endmodule

// SPI mode 0 receiver. SCK <= clk/4.
module spi_slave (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       cs_n,
    input  wire       sck,
    input  wire       mosi,
    output reg        byte_valid,
    output wire [7:0] byte_out,
    output reg        first,       // first byte after CS_n fell
    output wire       cs_rise
);
  reg [2:0] sck_s;
  reg [2:0] cs_s;
  reg [1:0] mosi_s;

  always @(posedge clk) begin
    if (!rst_n) begin
      sck_s  <= 3'b111;
      cs_s   <= 3'b111;
      mosi_s <= 2'b00;
    end else begin
      sck_s  <= {sck_s[1:0], sck};
      cs_s   <= {cs_s[1:0], cs_n};
      mosi_s <= {mosi_s[0], mosi};
    end
  end

  wire sck_rise = sck_s[2:1] == 2'b01;
  wire active   = ~cs_s[1];
  assign cs_rise = cs_s[2:1] == 2'b01;

  reg [2:0] bitcnt;
  reg [7:0] shreg;
  reg       first_pending;
  assign byte_out = shreg;

  // rst_n is the shared reset flop. first is qualified by this copy,
  // not by that net.
  wire rst_first;
  rst_cap u_rst_first (
      .clk(clk),
      .d  (rst_n),
      .q  (rst_first)
  );

  always @(posedge clk) begin
    byte_valid <= 1'b0;
    if (!rst_n || !active) begin
      bitcnt        <= 3'd0;
      first_pending <= 1'b1;
      shreg         <= 8'd0;
    end else if (sck_rise) begin
      shreg  <= {shreg[6:0], mosi_s[1]};
      bitcnt <= bitcnt + 3'd1;
      if (bitcnt == 3'd7) begin
        byte_valid    <= 1'b1;
        first_pending <= 1'b0;
      end
    end
  end

  always @(posedge clk) begin
    if (!rst_first || !active) first <= 1'b0;
    else if (sck_rise && (bitcnt == 3'd7)) first <= first_pending;
  end
endmodule
