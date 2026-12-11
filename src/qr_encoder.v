`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
//
// Text stays in latches. A 6-bit index selects one byte through a balanced
// mux into an 8-bit shifter. The bit sent to the row builder is that
// shifter's top flip-flop. The builder walks placement order into a 29-bit
// row. VGA rotates that row once per symbol column; 29 columns bring it
// back for the next scanline. The walk runs in horizontal blank and uses
// its own function-module check, separate from the pixel decoder.
//
// EC codewords are computed during vertical blanking after a text commit.
module qr_encoder #(
    parameter            MAX_LEN      = 40,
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

  localparam S_IDLE = 2'd0;
  localparam S_RS   = 2'd1;
  localparam S_FILL = 2'd3;

  generate
    if (MAX_LEN != 40) begin : g_len
      illegal_max_len must_be_40();
    end
  endgenerate

  // Text latches. Data stays at the reset pattern until rst_q rises.
  // Enable uses rst_n only, so the latch closes while D is still the reset value.
  wire       rst_d = !rst_n || !rst_q;
  reg  [5:0] len;
  reg        we_q, inc_q;
  reg        text_open;

  localparam [TBITS-1:0] DEFAULT_FLAT = {DEFAULT_TEXT, {(TBITS - 8*15){1'b0}}};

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
      latch #(8) l_mem (
          .en((we_q && (len == gi[5:0])) || !rst_n),
          .d(d),
          .q(chars[8*(MAX_LEN-1-gi) +: 8])
      );
    end
  endgenerate

  // Keep the 2-bit encoding. A one-hot recode added a flop and a short
  // next-state path that hold repair then padded.
  (* fsm_encoding = "none" *) reg [1:0] state;
  reg [3:0]  phase;
  reg [9:0]  rk, fk;
  reg [7:0]  sh, msh;
  reg [5:0]  midx;
  reg [2:0]  mbit;
  reg        msg_go;
  reg [4:0]  right, vert;
  reg        j;
  reg        dirty, ec_valid, need_fill, held_valid;
  reg [4:0]  brow, held_row;
  reg [28:0] row_fill, row_disp;
  reg [ECBITS-1:0] ecr;

  wire [9:0] k         = (state == S_RS) ? rk : fk;
  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire       in_ec     = (k >= 10'd440) && (k < 10'd560);
  wire       rs_take   = (state == S_RS) && (phase < 4'd8);

  wire [5:0] rp1 = {1'b0, right} + 6'd1;
  wire       up  = ~rp1[1];
  wire [4:0] wc  = right - {4'b0, j};
  wire [4:0] wr  = up ? (5'd28 - vert) : vert;

  // Function modules are skipped while the row is filled. This check is
  // local so the pixel decoder does not sit on the fill path.
  wire mod_func;
  qr_mod_hit walk_hit (
      .r(wr),
      .c(wc),
      .is_func(mod_func)
  );
  wire walking   = (state == S_FILL) && (pix_x >= 10'd640);
  wire fill_take = walking && !mod_func;
  wire take      = rs_take || fill_take;
  wire ec_rot    = fill_take && in_ec;
  wire last_pos  = (right == 5'd1) && (vert == 5'd28) && (j == 1'b1);

  // Five groups of eight bytes. Each group is a 3-level mux, then one
  // more level picks the group. midx is a register, so k is not on this cone.
  wire [7:0] gbyte [0:4];
  generate
    genvar gs, bj;
    for (gs = 0; gs < 5; gs = gs + 1) begin : g_byte
      wire [7:0] b [0:7];
      for (bj = 0; bj < 8; bj = bj + 1) begin : g_b
        localparam integer idx = 8 * gs + bj;
        assign b[bj] = chars[8*(MAX_LEN-1-idx) +: 8];
      end
      wire [7:0] m0 = midx[0] ? b[1] : b[0];
      wire [7:0] m1 = midx[0] ? b[3] : b[2];
      wire [7:0] m2 = midx[0] ? b[5] : b[4];
      wire [7:0] m3 = midx[0] ? b[7] : b[6];
      wire [7:0] n0 = midx[1] ? m1 : m0;
      wire [7:0] n1 = midx[1] ? m3 : m2;
      assign gbyte[gs] = midx[2] ? n1 : n0;
    end
  endgenerate
  wire [7:0] glow = midx[4] ? (midx[3] ? gbyte[3] : gbyte[2])
                            : (midx[3] ? gbyte[1] : gbyte[0]);
  // midx 32..39 is group 4. 40..63 is past the text and reads as 0.
  wire       use_g4 = midx[5] & ~midx[4] & ~midx[3];
  wire [7:0] rd_byte = use_g4 ? gbyte[4] : (midx[5] ? 8'h00 : glow);

`ifdef SIM
  integer si;
  reg [7:0] rd_ref;
  always @* begin
    rd_ref = 8'h00;
    for (si = 0; si < MAX_LEN; si = si + 1)
      if (midx == si[5:0]) rd_ref = chars[8*(MAX_LEN-1-si) +: 8];
  end
  always @(midx or chars or rd_byte or rd_ref) begin
    #1;
    if (^midx !== 1'bx && rd_byte !== rd_ref)
      $error("byte mux midx=%0d got %02x ref %02x", midx, rd_byte, rd_ref);
  end
`endif

  wire [7:0] len8    = {2'b00, len};
  wire [7:0] pad     = k[3] ^ len[0] ? 8'h11 : 8'hEC;
  wire [2:0] len_idx = 3'd3 - k[2:0];
  wire [2:0] pad_idx = ~k[2:0];

  reg bit_v;
  always @* begin
    if (msg_go)                     bit_v = msh[7];
    else if (k >= 10'd560)          bit_v = 1'b0;
    else if (k >= 10'd440)          bit_v = ecr[ECBITS-1];
    else if (k < 10'd4)             bit_v = (k[1:0] == 2'd1);
    else if (k < 10'd12)            bit_v = len8[len_idx];
    else if (k < end_chars + 10'd4) bit_v = 1'b0;
    else                            bit_v = pad[pad_idx];
  end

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
  wire sym_col   = (qx >= 6'd4) && (qx < 6'd33);
  wire shift_col = sym_col && (sx == 4'd11);

  // 29 symbol columns per scanline. A circular shift of 29 puts column 0
  // back at the output, so the next scanline of this module row repeats.
  always @(posedge clk) begin
    if (!rst_n) row_disp <= 29'd0;
    else if (grab) row_disp <= row_fill;
    else if (shift_col) row_disp <= {row_disp[0], row_disp[28:1]};
  end
  assign sym_bit = row_disp[0];

  always @(posedge clk) begin
    if (!rst_n) begin
      len        <= DEFAULT_LEN;
      we_q       <= 1'b0;
      inc_q      <= 1'b0;
      text_open  <= 1'b0;
      state      <= S_IDLE;
      phase      <= 4'd0;
      rk         <= 10'd0;
      fk         <= 10'd0;
      sh         <= 8'd0;
      msh        <= 8'd0;
      midx       <= 6'd0;
      mbit       <= 3'd0;
      msg_go     <= 1'b0;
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
    end else begin
      we_q  <= wr_valid && (len < MAX_LEN) && !wr_start;
      inc_q <= we_q;
      if (wr_start) begin
        len        <= 6'd0;
        text_open  <= 1'b1;
        state      <= S_IDLE;
        ec_valid   <= 1'b0;
        need_fill  <= 1'b0;
        held_valid <= 1'b0;
        dirty      <= 1'b0;
        msh        <= 8'd0;
        midx       <= 6'd0;
        mbit       <= 3'd0;
        msg_go     <= 1'b0;
      end else begin
        if (inc_q) len <= len + 6'd1;
        if (commit) begin
          text_open <= 1'b0;
          dirty     <= 1'b1;
        end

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
          S_FILL: begin
            if (walking) begin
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
          end
          default: begin
            if (text_open) begin
            end else if (dirty && vblank) begin
              state  <= S_RS;
              phase  <= 4'd0;
              rk     <= 10'd0;
              sh     <= 8'd0;
              msh    <= 8'd0;
              midx   <= 6'd0;
              mbit   <= 3'd0;
              msg_go <= 1'b0;
            end else if (need_fill && ec_valid && !held_valid) begin
              state    <= S_FILL;
              right    <= 5'd28;
              vert     <= 5'd0;
              j        <= 1'b0;
              fk       <= 10'd0;
              row_fill <= 29'd0;
              msh      <= 8'd0;
              midx     <= 6'd0;
              mbit     <= 3'd0;
              msg_go   <= 1'b0;
            end
          end
        endcase

        // Byte load uses midx, not a compare on k. The first byte is
        // captured on the cycle before the message (k == 11). Later bytes
        // are captured when mbit wraps, if another message byte remains.
        if (take) begin
          if (!msg_go && (k == 10'd11)) begin
            msh    <= rd_byte;
            midx   <= midx + 6'd1;
            mbit   <= 3'd0;
            msg_go <= (len != 6'd0);
          end else if (msg_go) begin
            if (mbit == 3'd7) begin
              if (midx < len) begin
                msh  <= rd_byte;
                midx <= midx + 6'd1;
              end
              mbit <= 3'd0;
              if (midx >= len) msg_go <= 1'b0;
            end else begin
              msh  <= {msh[6:0], 1'b0};
              mbit <= mbit + 3'd1;
            end
          end
        end

        if (grab) begin
          held_valid <= 1'b0;
          need_fill  <= 1'b1;
          if (show_r == 5'd28) brow <= 5'd0;
          else                 brow <= show_r + 5'd1;
        end
      end
    end
  end
endmodule
