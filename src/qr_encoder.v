`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
// rd_bit is bit rd_k (0..566, MSB first) of the codeword stream, three clocks later.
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
  // Data stays at the reset pattern until rst_q rises. Enable uses rst_n only,
  // so the latch closes on the earlier edge while D is still the reset value.
  wire       rst_d = !rst_n || !rst_q;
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

  wire [7:0]       wd0 = rst_d ? 8'h00 : wr_byte;
  wire [7:0]       wd1 = rst_d ? 8'hFF : wr_byte;
  wire [TBITS-1:0] chars;
  genvar gi, bi;
  generate
    for (gi = 0; gi < MAX_LEN; gi = gi + 1) begin : g_ram
      localparam [7:0] RV = DEFAULT_FLAT[8*(MAX_LEN-1-gi) +: 8];
      wire [7:0] d;
      for (bi = 0; bi < 8; bi = bi + 1) begin : g_d
        assign d[bi] = RV[bi] ? wd1[bi] : wd0[bi];
      end
      latch #(8) l_mem (.en((we_q && (len == gi)) || !rst_n), .d(d), .q(chars[8*(MAX_LEN-1-gi) +: 8]));
    end
  endgenerate

  // Codeword stream read.
  // The bit address is registered before the 1-bit mux, so k[0] does not
  // fan out into every message bit in the same cycle.
  reg  [ECBITS-1:0] ecr;
  reg               busy;
  reg  [8:0]        ek;
  reg  [9:0]        k;
  always @(posedge clk) k <= busy ? {1'b0, ek} : rd_k;

  localparam [2:0] K_ZERO = 3'd0;
  localparam [2:0] K_EC   = 3'd1;
  localparam [2:0] K_MODE = 3'd2;
  localparam [2:0] K_LEN  = 3'd3;
  localparam [2:0] K_DATA = 3'd4;
  localparam [2:0] K_PAD  = 3'd5;

  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire [9:0] data_off  = k - 10'd12;
  wire [9:0] ec_off    = k - 10'd440;
  wire       _unused   = &{data_off[9], ec_off[9:7]};

  reg [2:0] kind_c;
  reg [5:0] bidx_c;
  reg [2:0] bitn_c;
  always @* begin
    kind_c = K_ZERO;
    bidx_c = 6'd0;
    bitn_c = 3'd0;
    if (k >= 10'd560) begin
      kind_c = K_ZERO;
    end else if (k >= 10'd440) begin
      kind_c = K_EC;
      bidx_c = {2'b00, ec_off[6:3]};
      bitn_c = ec_off[2:0];
    end else if (k < 10'd4) begin
      kind_c = K_MODE;
      bitn_c = k[2:0];
    end else if (k < 10'd12) begin
      kind_c = K_LEN;
      bitn_c = k[2:0] - 3'd4;
    end else if (k < end_chars) begin
      kind_c = K_DATA;
      bidx_c = data_off[8:3];
      bitn_c = data_off[2:0];
    end else if (k < end_chars + 10'd4) begin
      kind_c = K_ZERO;
    end else begin
      kind_c = K_PAD;
      bitn_c = k[2:0];
    end
  end

  reg [2:0] kind_q;
  reg [5:0] bidx_q;
  reg [2:0] bitn_q;
  reg [7:0] len8_q;
  reg       k3_q, len0_q;
  always @(posedge clk) begin
    if (!rst_n) begin
      kind_q <= K_ZERO;
      bidx_q <= 6'd0;
      bitn_q <= 3'd0;
      len8_q <= 8'd0;
      k3_q   <= 1'b0;
      len0_q <= 1'b0;
    end else begin
      kind_q <= kind_c;
      bidx_q <= bidx_c;
      bitn_q <= bitn_c;
      len8_q <= {2'b00, len};
      k3_q   <= k[3];
      len0_q <= len[0];
    end
  end

  // 1-bit mux from the registered address. Same shape as the old
  // chars[idx] read, but the address is already a register.
  wire [8:0] data_at = {bidx_q, bitn_q};
  wire [9:0] txt_full = (TBITS - 10'd1) - {1'b0, data_at};
  wire [8:0] txt_idx  = txt_full[9] ? 9'd0 : txt_full[8:0];
  wire [6:0] ec_at    = {bidx_q[3:0], bitn_q};
  wire [7:0] ec_full  = (ECBITS - 8'd1) - {1'b0, ec_at};
  wire [6:0] ec_idx   = ec_full[7] ? 7'd0 : ec_full[6:0];
  wire [7:0] pad_byte = (k3_q ^ len0_q) ? 8'h11 : 8'hEC;

  reg bit_v;
  always @* begin
    case (kind_q)
      K_EC:    bit_v = ecr[ec_idx];
      K_MODE:  bit_v = (bitn_q == 3'd1);
      K_LEN:   bit_v = len8_q[3'd7 - bitn_q];
      K_DATA:  bit_v = chars[txt_idx];
      K_PAD:   bit_v = pad_byte[3'd7 - bitn_q];
      default: bit_v = 1'b0;
    endcase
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
  reg               dirty;
  reg               rst_ec_n;
  reg  [3:0]        step_q;
  wire [7:0]        fb       = sh ^ ecr[ECBITS-1 -: 8];
  wire [ECBITS-1:0] ec_shift = {ecr[ECBITS-9:0], 8'h00};
  wire [ECBITS-1:0] ec_next;
  generate
    for (gi = 0; gi < N_EC; gi = gi + 1) begin : g_rs
      assign ec_next[8*gi +: 8] = ec_shift[8*gi +: 8] ^ gmul(fb, GEN[8*gi +: 8]);
    end
  endgenerate

  wire go = !busy && dirty && vblank && (step_q == 4'd0);

  // rst_ec_n is a private copy so reset does not share the text-RAM fanout
  // into the gated EC flops.
  wire ec_clk;
  wire ec_clr = go || !rst_ec_n;
  // step_q[3] matches the extra codeword-address register.
  clock_gate ec_cg (.clk(clk), .en(ec_clr || step_q[3]), .gclk(ec_clk));
  always @(posedge ec_clk) ecr <= ec_clr ? {ECBITS{1'b0}} : ec_next;

  always @(posedge clk) sh <= {sh[6:0], bit_q};

  always @(posedge clk) begin
    if (!rst_n) begin
      busy     <= 1'b0;
      dirty    <= 1'b1;
      ek       <= 9'd0;
      step_q   <= 4'd0;
      rst_ec_n <= 1'b0;
    end else begin
      rst_ec_n <= 1'b1;
      dirty    <= commit | (dirty & ~go);
      step_q   <= {step_q[2:0], busy && (ek[2:0] == 3'd7)};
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
