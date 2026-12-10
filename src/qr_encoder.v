`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
// rd_bit is bit rd_k (0..566, MSB first) of the codeword stream, two clocks later.
// EC codewords are computed during vblank after commit.
module qr_encoder #(
    parameter            MAX_LEN      = 53,
    parameter [8*15-1:0] DEFAULT_TEXT = "tinytapeout.com",
    parameter [5:0]      DEFAULT_LEN  = 6'd15
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rst_q,
    input  wire       wr_start,
    input  wire       wr_valid,
    input  wire [7:0] wr_byte,
    input  wire       commit,
    input  wire       vblank,
    input  wire [9:0] rd_k,
    output wire       rd_bit
);
  localparam N_EC    = 15;
  localparam TBITS   = 8 * MAX_LEN;
  localparam ECBITS  = 8 * N_EC;

  // Text RAM (latches). Reset loads DEFAULT_TEXT.
  // in_reset stays high for both registered reset stages so latch data is the
  // idle value on every cycle of the reset pulse, not spi data for one beat.
  wire in_reset = !rst_n || !rst_q;
  reg  [5:0] len;
  reg        we_q, inc_q;

  always @(posedge clk) begin
    if (!rst_n) begin
      len   <= DEFAULT_LEN;
      we_q  <= 1'b0;
      inc_q <= 1'b0;
    end else begin
      we_q  <= wr_valid && (len < MAX_LEN);
      inc_q <= we_q;
      if (wr_start)   len <= 6'd0;
      else if (inc_q) len <= len + 6'd1;
    end
  end

  localparam [TBITS-1:0] DEFAULT_FLAT = {DEFAULT_TEXT, {(TBITS-120){1'b0}}};

  wire [7:0]       wd0 = in_reset ? 8'h00 : wr_byte;  // reset value 0
  wire [7:0]       wd1 = in_reset ? 8'hFF : wr_byte;  // reset value 1
  wire [TBITS-1:0] chars;
  genvar gi, bi;
  generate
    for (gi = 0; gi < MAX_LEN; gi = gi + 1) begin : g_ram
      localparam [7:0] RV = DEFAULT_FLAT[8*(MAX_LEN-1-gi) +: 8];
      wire [7:0] d;
      for (bi = 0; bi < 8; bi = bi + 1) begin : g_d
        assign d[bi] = RV[bi] ? wd1[bi] : wd0[bi];
      end
      latch #(8) l_mem (.en((we_q && (len == gi)) || in_reset), .d(d), .q(chars[8*(MAX_LEN-1-gi) +: 8]));
    end
  endgenerate

  // Codeword stream read
  reg  [ECBITS-1:0] ecr;
  reg               busy;
  reg  [8:0]        ek;
  reg  [9:0]        k;
  always @(posedge clk) begin
    if (!rst_n) k <= 10'd0;
    else        k <= busy ? {1'b0, ek} : rd_k;
  end

  wire [9:0] kk        = k - 10'd12;
  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire [7:0] len8      = {2'b00, len};
  wire [7:0] pad       = k[3] ^ len[0] ? 8'h11 : 8'hEC;
  wire [9:0] ec_idx    = 10'd559 - k;
  wire [9:0] txt_idx   = (TBITS - 1) - kk;
  wire [2:0] len_idx   = 3'd3 - k[2:0];
  wire [2:0] pad_idx   = ~k[2:0];
  wire       _unused   = &{ec_idx[9:7], txt_idx[9]};

  reg bit_v;
  always @* begin
    if (k >= 10'd560)                bit_v = 1'b0;               // remainder
    else if (k >= 10'd440)           bit_v = ecr[ec_idx[6:0]];
    else if (k < 10'd4)              bit_v = (k[1:0] == 2'd1);  // mode 0100
    else if (k < 10'd12)             bit_v = len8[len_idx];
    else if (k < end_chars)          bit_v = chars[txt_idx[8:0]];
    else if (k < end_chars + 10'd4)  bit_v = 1'b0;               // terminator
    else                             bit_v = pad[pad_idx];
  end
  reg bit_q;
  always @(posedge clk) begin
    if (!rst_n) bit_q <= 1'b0;
    else        bit_q <= bit_v;
  end
  assign rd_bit = bit_q;

  // Reed-Solomon, GF(256) poly 0x11D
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

  localparam [ECBITS-1:0] GEN = 120'h1d_c4_6f_a3_70_4a_0a_69_69_8b_84_97_20_86_1a;

  reg  [7:0]        sh;
  reg  [7:0]        fb_q;
  reg               dirty;
  reg  [3:0]        step_q;
  wire [7:0]        fb       = sh ^ ecr[ECBITS-1 -: 8];
  wire [ECBITS-1:0] ec_shift = {ecr[ECBITS-9:0], 8'h00};
  wire [ECBITS-1:0] ec_next;
  generate
    for (gi = 0; gi < N_EC; gi = gi + 1) begin : g_rs
      assign ec_next[8*gi +: 8] = ec_shift[8*gi +: 8] ^ gmul(fb_q, GEN[8*gi +: 8]);
    end
  endgenerate

  wire go = !busy && dirty && vblank && (step_q == 4'd0);

  // Two-stage EC update: capture feedback on clk, then apply the 15-byte GF
  // mul on a gated clock so the heavy cone is not retimed every cycle.
  wire ec_clr = go || !rst_n;
  always @(posedge clk) begin
    if (ec_clr)          fb_q <= 8'd0;
    else if (step_q[2])  fb_q <= fb;
  end
  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(ec_clr || step_q[3]), .gclk(ec_clk));
  always @(posedge ec_clk) ecr <= ec_clr ? {ECBITS{1'b0}} : ec_next;

  always @(posedge clk) begin
    if (!rst_n) sh <= 8'd0;
    else        sh <= {sh[6:0], bit_q};
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      busy   <= 1'b0;
      dirty  <= 1'b1;
      ek     <= 9'd0;
      step_q <= 4'd0;
    end else begin
      dirty  <= commit | (dirty & ~go);
      step_q <= {step_q[2:0], busy && (ek[2:0] == 3'd7)};
      if (go) begin
        busy <= 1'b1;
        ek   <= 9'd0;
      end else if (busy) begin
        ek <= ek + 9'd1;
        if (ek == 9'd439) busy <= 1'b0;
      end
    end
  end
endmodule
