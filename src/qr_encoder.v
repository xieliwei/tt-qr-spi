`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
//
// Codeword bits are not selected by a parallel mux. The 40 stored bytes sit
// in a shift register: each bit is a mux between its reset value and the
// neighbour bit. Readout walks the QR placement once per module row (one
// position per clock) and drops the current bit into that row. VGA shifts
// the row and shows one flip-flop. A module is 12 pixels, so the walk for
// the next row finishes during the row on screen.
//
// EC codewords are computed during vblank after the text load has finished.
module qr_encoder #(
    parameter            MAX_LEN      = 53,
    parameter [8*15-1:0] DEFAULT_TEXT = "tinytapeout.com",
    parameter [5:0]      DEFAULT_LEN  = 6'd15
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       wr_start,
    input  wire       wr_valid,
    input  wire [7:0] wr_byte,
    input  wire       commit,
    input  wire       vblank,
    input  wire [9:0] pix_x,
    input  wire [5:0] qx,
    input  wire [5:0] qy,
    input  wire [3:0] sx,
    input  wire [3:0] sy,
    output wire       sym_bit
);
  localparam N_EC   = 15;
  localparam TBITS  = 8 * MAX_LEN;
  localparam ECBITS = 8 * N_EC;

  localparam S_IDLE  = 2'd0;
  localparam S_RS    = 2'd1;
  localparam S_ALIGN = 2'd2;
  localparam S_FILL  = 2'd3;

  // Sliced reset so one net does not enable all 320 message flops.
  reg [7:0] rst_w;
  always @(posedge clk) rst_w <= {8{~rst_n}};

  // The shift slices below are 8 x 40 bits.
  generate
    if (MAX_LEN != 40) begin : g_len
      illegal_max_len must_be_40();
    end
  endgenerate

  reg [ECBITS-1:0] ecr;
  reg [TBITS-1:0]  msg;

  reg [5:0]  len;
  reg        loading, flush_req;
  reg [8:0]  scnt;
  reg [7:0]  sbyte;
  reg [3:0]  sleft;
  reg [8:0]  mpos;
  reg [1:0]  state;
  reg [3:0]  phase;
  reg [9:0]  rk, fk;
  reg [7:0]  sh;
  reg [4:0]  right, vert;
  reg        j;
  reg        dirty, ec_valid, need_fill, held_valid;
  reg [4:0]  brow, held_row;
  reg [28:0] row_fill, row_disp, row_hold;

  localparam [TBITS-1:0] DEFAULT_FLAT = {DEFAULT_TEXT, {(TBITS - 8*15){1'b0}}};

  wire capturing    = wr_valid && loading && (sleft == 4'd0) && (len < MAX_LEN);
  wire shifting_data = (sleft != 4'd0);
  wire shifting_zero = loading && flush_req && (sleft == 4'd0) && (scnt < 9'd320) && !capturing;
  wire do_load       = shifting_data || shifting_zero;
  wire load_bit      = shifting_data ? sbyte[7] : 1'b0;

  wire [9:0] k         = (state == S_RS) ? rk : fk;
  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire       in_msg    = (k >= 10'd12) && (k < end_chars);
  wire       in_ec     = (k >= 10'd440) && (k < 10'd560);
  wire       rs_take   = (state == S_RS) && (phase < 4'd8);
  wire [5:0] rp1       = {1'b0, right} + 6'd1;
  wire       up        = ~rp1[1];
  wire [4:0] wc        = right - {4'b0, j};
  wire [4:0] wr        = up ? (5'd28 - vert) : vert;

  wire pat_func, pat_dark, pat_mask;
  qr_render pat (
      .r(wr), .c(wc),
      .is_func(pat_func), .func_dark(pat_dark), .mask(pat_mask)
  );
  wire _pat_unused = pat_dark ^ pat_mask;

  wire fill_take = (state == S_FILL) && !pat_func;
  wire sh_rot    = ((rs_take || fill_take) && in_msg) || (state == S_ALIGN);
  wire ec_rot    = fill_take && in_ec;
  wire last_pos  = (right == 5'd1) && (vert == 5'd28) && (j == 1'b1);

  wire            din0   = do_load ? load_bit : msg[TBITS-1];
  wire            msg_en = (|rst_w) || do_load || sh_rot;
  wire            msg_clk;
  clock_gate msg_cg (.clk(clk), .en(msg_en), .gclk(msg_clk));

  // Load (reset value, or a bit shifted in from SPI / zero pad) or rotate.
  always @(posedge msg_clk) begin
    if (rst_w[0]) msg[ 39:  0] <= DEFAULT_FLAT[ 39:  0];
    else          msg[ 39:  0] <= {msg[38:0], din0};
    if (rst_w[1]) msg[ 79: 40] <= DEFAULT_FLAT[ 79: 40];
    else          msg[ 79: 40] <= msg[78:39];
    if (rst_w[2]) msg[119: 80] <= DEFAULT_FLAT[119: 80];
    else          msg[119: 80] <= msg[118:79];
    if (rst_w[3]) msg[159:120] <= DEFAULT_FLAT[159:120];
    else          msg[159:120] <= msg[158:119];
    if (rst_w[4]) msg[199:160] <= DEFAULT_FLAT[199:160];
    else          msg[199:160] <= msg[198:159];
    if (rst_w[5]) msg[239:200] <= DEFAULT_FLAT[239:200];
    else          msg[239:200] <= msg[238:199];
    if (rst_w[6]) msg[279:240] <= DEFAULT_FLAT[279:240];
    else          msg[279:240] <= msg[278:239];
    if (rst_w[7]) msg[319:280] <= DEFAULT_FLAT[319:280];
    else          msg[319:280] <= msg[318:279];
  end

  wire [7:0] len8    = {2'b00, len};
  wire [7:0] pad     = k[3] ^ len[0] ? 8'h11 : 8'hEC;
  wire [2:0] len_idx = 3'd3 - k[2:0];
  wire [2:0] pad_idx = ~k[2:0];

  reg bit_v;
  always @* begin
    if (k >= 10'd560)               bit_v = 1'b0;
    else if (k >= 10'd440)          bit_v = ecr[ECBITS-1];
    else if (k < 10'd4)             bit_v = (k[1:0] == 2'd1);
    else if (k < 10'd12)            bit_v = len8[len_idx];
    else if (k < end_chars)         bit_v = msg[TBITS-1];
    else if (k < end_chars + 10'd4) bit_v = 1'b0;
    else                            bit_v = pad[pad_idx];
  end

  // Reed-Solomon, GF(256) poly 0x11D. One byte per 9 clocks.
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

  wire [7:0]        fb       = sh ^ ecr[ECBITS-1 -: 8];
  wire [ECBITS-1:0] ec_shift = {ecr[ECBITS-9:0], 8'h00};
  wire [ECBITS-1:0] ec_next;
  genvar gi;
  generate
    for (gi = 0; gi < N_EC; gi = gi + 1) begin : g_rs
      assign ec_next[8*gi +: 8] = ec_shift[8*gi +: 8] ^ gmul(fb, GEN[8*gi +: 8]);
    end
  endgenerate

  wire ec_clr = (state == S_RS) && (phase == 4'd0) && (rk == 10'd0);
  wire rs_upd = (state == S_RS) && (phase == 4'd8);
  wire ec_en  = ~rst_n || ec_clr || rs_upd || ec_rot;
  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(ec_en), .gclk(ec_clk));
  always @(posedge ec_clk) begin
    if (!rst_n || ec_clr) ecr <= {ECBITS{1'b0}};
    else if (rs_upd)      ecr <= ec_next;
    else                  ecr <= {ecr[ECBITS-2:0], ecr[ECBITS-1]};
  end

  wire [5:0] show_r6 = qy - 6'd4;
  wire [4:0] show_r  = show_r6[4:0];
  wire grab = (pix_x == 10'd0) && (sy == 4'd0) && (qy >= 6'd4) && (qy < 6'd33)
              && held_valid && (held_row == show_r);
  wire sym_col     = (qx >= 6'd4) && (qx < 6'd33);
  wire shift_col   = sym_col && (sx == 4'd11);
  // Each module row is 12 scanlines. Reload the row at the start of every line
  // so the shift during one line does not wipe the bits for the next line.
  wire line_reload = (pix_x == 10'd0) && (sy != 4'd0) && (qy >= 6'd4) && (qy < 6'd33);

  always @(posedge clk) begin
    if (!rst_n) begin
      row_disp <= 29'd0;
      row_hold <= 29'd0;
    end else if (grab) begin
      row_disp <= row_fill;
      row_hold <= row_fill;
    end else if (line_reload) begin
      row_disp <= row_hold;
    end else if (shift_col) begin
      row_disp <= {1'b0, row_disp[28:1]};
    end
  end
  assign sym_bit = row_disp[0];

  always @(posedge clk) begin
    if (!rst_n) begin
      len        <= DEFAULT_LEN;
      loading    <= 1'b0;
      flush_req  <= 1'b0;
      scnt       <= 9'd0;
      sbyte      <= 8'd0;
      sleft      <= 4'd0;
      mpos       <= 9'd0;
      state      <= S_IDLE;
      phase      <= 4'd0;
      rk         <= 10'd0;
      fk         <= 10'd0;
      sh         <= 8'd0;
      right      <= 5'd0;
      vert       <= 5'd0;
      j          <= 1'b0;
      dirty      <= 1'b1;
      ec_valid   <= 1'b0;
      need_fill  <= 1'b0;
      held_valid <= 1'b0;
      brow       <= 5'd0;
      held_row   <= 5'd0;
      row_fill   <= 29'd0;
    end else if (wr_start) begin
      len       <= 6'd0;
      loading   <= 1'b1;
      flush_req <= 1'b0;
      scnt      <= 9'd0;
      sleft     <= 4'd0;
      state     <= S_IDLE;
      dirty     <= 1'b1;
      ec_valid  <= 1'b0;
      need_fill <= 1'b0;
      held_valid<= 1'b0;
    end else begin
      if (commit && loading) flush_req <= 1'b1;

      if (capturing) begin
        sbyte <= wr_byte;
        sleft <= 4'd8;
        len   <= len + 6'd1;
      end else if (shifting_data || shifting_zero) begin
        if (shifting_data) begin
          sbyte <= {sbyte[6:0], 1'b0};
          sleft <= sleft - 4'd1;
        end
        scnt <= scnt + 9'd1;
        if (scnt == 9'd319) begin
          loading   <= 1'b0;
          flush_req <= 1'b0;
          mpos      <= 9'd0;
        end
      end

      if (sh_rot) mpos <= (mpos == 9'd319) ? 9'd0 : mpos + 9'd1;

      case (state)
        S_RS: begin
          if (phase < 4'd8) begin
            sh    <= {sh[6:0], bit_v};
            rk    <= rk + 10'd1;
            phase <= phase + 4'd1;
          end else begin
            phase <= 4'd0;
            if (rk == 10'd440) begin
              state     <= S_IDLE;
              dirty     <= 1'b0;
              ec_valid  <= 1'b1;
              need_fill <= 1'b1;
              brow      <= 5'd0;
            end
          end
        end
        S_ALIGN: begin
          if ((mpos == 9'd319) || (mpos == 9'd0)) state <= S_IDLE;
        end
        S_FILL: begin
          if (fill_take && (wr == brow)) row_fill[wc] <= bit_v;
          if (fill_take) fk <= fk + 10'd1;
`ifdef SIM
          if (last_pos && ((fk + {9'd0, fill_take}) != 10'd567))
            $error("codeword walk ended at %0d", fk + {9'd0, fill_take});
`endif
          if (j == 1'b0) begin
            j <= 1'b1;
          end else if (vert != 5'd28) begin
            j    <= 1'b0;
            vert <= vert + 5'd1;
          end else if (!last_pos) begin
            j    <= 1'b0;
            vert <= 5'd0;
            if (right == 5'd8) right <= 5'd5;
            else               right <= right - 5'd2;
          end else begin
            state      <= S_IDLE;
            held_valid <= 1'b1;
            held_row   <= brow;
            need_fill  <= 1'b0;
          end
        end
        default: begin
          if (loading) begin
          end else if ((mpos != 9'd0) && (dirty || need_fill || ec_valid)) begin
            state <= S_ALIGN;
          end else if (dirty && vblank) begin
            state <= S_RS;
            phase <= 4'd0;
            rk    <= 10'd0;
            sh    <= 8'd0;
          end else if (need_fill && ec_valid && !held_valid) begin
            state    <= S_FILL;
            right    <= 5'd28;
            vert     <= 5'd0;
            j        <= 1'b0;
            fk       <= 10'd0;
            row_fill <= 29'd0;
          end
        end
      endcase

      if (grab) begin
        held_valid <= 1'b0;
        need_fill  <= 1'b1;
        if (show_r == 5'd28) brow <= 5'd0;
        else                 brow <= show_r + 5'd1;
      end
    end
  end
endmodule
