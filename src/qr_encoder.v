`default_nettype none

// QR version 1-L, byte mode. Text store and Reed-Solomon encoder.
// rd_bit is bit rd_k (0..207, MSB first) of the codeword stream.
// EC codewords are computed during vblank after commit.
module qr_encoder #(
    parameter            HAS_DEFAULT  = 1,
    parameter [8*15-1:0] DEFAULT_TEXT = "tinytapeout.com",
    parameter [4:0]      DEFAULT_LEN  = 5'd15
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       wr_start,
    input  wire       wr_valid,
    input  wire [7:0] wr_byte,
    input  wire       commit,
    input  wire       vblank,
    input  wire [7:0] rd_k,
    output wire       rd_bit
);
  localparam MAX_LEN = 17;

  // Text RAM (latches)
  reg  [4:0] len;
  reg        dflt;
  reg        we_q, inc_q;

  always @(posedge clk) begin
    if (!rst_n) begin
      len   <= HAS_DEFAULT ? DEFAULT_LEN : 5'd0;
      dflt  <= HAS_DEFAULT != 0;
      we_q  <= 1'b0;
      inc_q <= 1'b0;
    end else begin
      we_q  <= wr_valid && (len < MAX_LEN);
      inc_q <= we_q;
      if (wr_start) begin
        len  <= 5'd0;
        dflt <= 1'b0;
      end else if (inc_q) begin
        len <= len + 5'd1;
      end
    end
  end

  wire [8*MAX_LEN-1:0] chars;
  genvar gi;
  generate
    for (gi = 0; gi < MAX_LEN; gi = gi + 1) begin : g_ram
      reg [7:0] mem;
      wire gate = we_q && (len == gi);
      always @* if (gate) mem = wr_byte;
      assign chars[8*(MAX_LEN-1-gi) +: 8] = mem;
    end
  endgenerate

  localparam [8*MAX_LEN-1:0] DEFAULT_FLAT = {DEFAULT_TEXT, {(8*(MAX_LEN-15)){1'b0}}};

  // Codeword stream read
  reg  [55:0] ecr;
  reg         busy;
  reg  [7:0]  ek;
  wire [7:0]  k = busy ? ek : rd_k;

  wire [7:0] kk        = k - 8'd12;
  wire [7:0] end_chars = {len, 3'b000} + 8'd12;
  wire [7:0] len8      = {3'b000, len};
  wire [7:0] pad       = k[3] ^ len[0] ? 8'h11 : 8'hEC;
  wire [7:0] ec_idx    = 8'd207 - k;
  wire [7:0] txt_idx   = 8'd135 - kk;
  wire [2:0] len_idx   = 3'd3 - k[2:0];
  wire [2:0] pad_idx   = ~k[2:0];
  wire       _unused   = &{ec_idx[7:6]};

  reg bit_v;
  always @* begin
    if (k >= 8'd152)                 bit_v = ecr[ec_idx[5:0]];
    else if (k < 8'd4)               bit_v = (k[1:0] == 2'd1);  // mode 0100
    else if (k < 8'd12)              bit_v = len8[len_idx];
    else if (k < end_chars)          bit_v = (HAS_DEFAULT != 0 && dflt) ? DEFAULT_FLAT[txt_idx] : chars[txt_idx];
    else if (k < end_chars + 8'd4)   bit_v = 1'b0;               // terminator
    else                             bit_v = pad[pad_idx];
  end
  assign rd_bit = bit_v;

  // Reed-Solomon, GF(256) poly 0x11D, 7 EC codewords
  function [7:0] gmul(input [7:0] a, input [7:0] b);
    integer i;
    reg [7:0] r, x;
    begin
      r = 8'd0;
      x = a;
      for (i = 0; i < 8; i = i + 1) begin
        if (b[i]) r = r ^ x;
        x = {x[6:0], 1'b0} ^ (x[7] ? 8'h1D : 8'h00);
      end
      gmul = r;
    end
  endfunction

  localparam [55:0] GEN = 56'h7f_7a_9a_a4_0b_44_75;

  reg  [6:0]  sh;
  reg         dirty;
  wire [7:0]  cw       = {sh, bit_v};
  wire [55:0] ec_cur   = (ek[7:3] == 5'd0) ? 56'd0 : ecr;
  wire [7:0]  fb       = cw ^ ec_cur[55:48];
  wire [55:0] ec_shift = {ec_cur[47:0], 8'h00};
  wire [55:0] ec_next;
  generate
    for (gi = 0; gi < 7; gi = gi + 1) begin : g_rs
      assign ec_next[8*gi +: 8] = ec_shift[8*gi +: 8] ^ gmul(fb, GEN[8*gi +: 8]);
    end
  endgenerate

  wire go = !busy && dirty && vblank;

  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(busy && ek[2:0] == 3'd7), .gclk(ec_clk));
  always @(posedge ec_clk) ecr <= ec_next;

  always @(posedge clk) sh <= cw[6:0];

  always @(posedge clk) begin
    if (!rst_n) begin
      busy  <= 1'b0;
      dirty <= 1'b1;
    end else begin
      dirty <= commit | (dirty & ~go);
      if (go) begin
        busy <= 1'b1;
        ek   <= 8'd0;
      end else if (busy) begin
        ek <= ek + 8'd1;
        if (ek == 8'd151) busy <= 1'b0;
      end
    end
  end
endmodule
