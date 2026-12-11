`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
//
// Text stays in latches. bidx, a flop, selects the byte that loads the shifter,
// so that mux does not wait on the codeword counter. Placement walks one module
// at a time on its own decoder: classify on one clock, paint the row on the
// next. VGA only shifts the finished row.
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

  // Text latches. Their enable is its own flop, same phase as rst_n, so the
  // latch still closes while D is the reset value. The shared reset was a
  // delay-buffer chain into the flops (max_ss slack -7.878 ns).
  reg        rst_mem;
  always @(posedge clk) rst_mem <= rst_n;
  wire       rst_d = !rst_mem || !rst_q;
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
          .en((we_q && (len == gi[5:0])) || !rst_mem),
          .d(d),
          .q(chars[8*(MAX_LEN-1-gi) +: 8])
      );
    end
  endgenerate

  // Binary encoding. One-hot added a third flop and put S_RS on the byte-mux select.
  (* fsm_encoding = "none" *)
  reg [1:0]  state;
  reg [3:0]  phase;
  reg [9:0]  rk, fk;
  reg [7:0]  sh, msh, byte_q;
  // Byte-mux select. A flop, so the 40-way text mux does not wait on k.
  reg [5:0]  bidx;
  // Walk is two cycles. func_q and dark_q are captured the cycle before they
  // are used. walk_ph resets to 0, so those two have no reset pin.
  reg        walk_ph, col6;
  reg        func_q, dark_q;
  // phase==8 is known while phase==7, so the EC write mux does not wait on
  // the phase comparator.
  reg        do_rs;
  reg [4:0]  right, vert;
  reg        j;
  reg        dirty, ec_valid, need_fill, held_valid;
  reg [4:0]  brow, held_row;
  reg [28:0] row_fill, row_disp;
  reg [ECBITS-1:0] ecr;

  wire [9:0] k         = (state == S_RS) ? rk : fk;
  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire [9:0] kk        = k - 10'd12;
  wire       in_msg    = (k >= 10'd12) && (k < end_chars);
  wire       in_ec     = (k >= 10'd440) && (k < 10'd560);
  wire       rs_take   = (state == S_RS) && (phase < 4'd8);

  wire [5:0] rp1 = {1'b0, right} + 6'd1;
  wire       up  = ~rp1[1];
  wire [4:0] wc  = right - {4'b0, j};
  wire [4:0] wr  = up ? (5'd28 - vert) : vert;

  // Private decoder. One cycle to classify, the next to write the module.
  wire walking   = (state == S_FILL);
  wire consume   = walking && walk_ph;
  wire fill_take = consume && !func_q;
  // The placement walk skips column 6. col6 paints that timing column.
  wire [4:0] dec_r = col6 ? brow : wr;
  wire [4:0] dec_c = col6 ? 5'd6 : wc;
  wire is_func, func_dark, mask_w;
  qr_render dec (
      .r(dec_r), .c(dec_c),
      .is_func(is_func), .func_dark(func_dark), .mask(mask_w)
  );
  wire take      = rs_take || fill_take;
  wire ec_rot    = fill_take && in_ec;
  wire last_pos  = (right == 5'd1) && (vert == 5'd28) && (j == 1'b1);

  // Next message byte, loaded on the clock before its first bit is used.
  wire load_msh = take && ((k == 10'd11) || (in_msg && (kk[2:0] == 3'd7) && ((k + 10'd1) < end_chars)));

  // Eight-deep groups, then a 5-way pick. A 40-deep chain was the slow
  // path; a full binary tree missed placement by 22 cells.
  wire [7:0] grp [0:4];
  genvar gj;
  generate
    for (gj = 0; gj < 5; gj = gj + 1) begin : g_grp
      wire [7:0] e [0:7];
      for (gi = 0; gi < 8; gi = gi + 1) begin : g_e
        if ((8*gj + gi) < MAX_LEN) begin : g_hit
          assign e[gi] = (bidx[2:0] == gi[2:0]) ? chars[8*(MAX_LEN-1-(8*gj+gi)) +: 8] : 8'h00;
        end else begin : g_pad
          assign e[gi] = 8'h00;
        end
      end
      // Balanced, same gates as a chain, so the byte select is three ORs deep.
      wire [7:0] p0 = e[0] | e[1];
      wire [7:0] p1 = e[2] | e[3];
      wire [7:0] p2 = e[4] | e[5];
      wire [7:0] p3 = e[6] | e[7];
      assign grp[gj] = (p0 | p1) | (p2 | p3);
    end
  endgenerate
  // Binary pick. bidx 32..39 is group 4.
  wire [7:0] grp_lo  = bidx[3] ? grp[1] : grp[0];
  wire [7:0] grp_hi  = bidx[3] ? grp[3] : grp[2];
  wire [7:0] grp_mid = bidx[4] ? grp_hi : grp_lo;
  wire [7:0] rd_byte = bidx[5] ? grp[4] : grp_mid;

  wire [7:0] len8    = {2'b00, len};
  // end_chars[3] is ~len[0]. Using it keeps the pad off the len[0] net,
  // which the hold repair had covered with delay cells into bidx.
  wire [7:0] pad     = k[3] ^ ~end_chars[3] ? 8'h11 : 8'hEC;
  wire [2:0] len_idx = 3'd3 - k[2:0];
  wire [2:0] pad_idx = ~k[2:0];

  reg bit_v;
  always @* begin
    if (k >= 10'd560)               bit_v = 1'b0;
    else if (k >= 10'd440)          bit_v = ecr[ECBITS-1];
    else if (k < 10'd4)             bit_v = (k[1:0] == 2'd1);
    else if (k < 10'd12)            bit_v = len8[len_idx];
    else if (in_msg)                bit_v = msh[7];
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

  // High during the first RS cycle. A flop, so state and rst_n are not
  // in the data pin of all 120 EC flops.
  reg  do_clr;
  reg  ec_pulse;
  wire ec_en = ec_pulse;
  wire arm_clear = (state == S_IDLE) && !text_open && dirty && vblank;
  wire arm_rot   = walking && !walk_ph && !is_func && in_ec;
  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(ec_en), .gclk(ec_clk));
  always @(posedge ec_clk) begin
    if (do_clr)           ecr <= {ECBITS{1'b0}};
    else if (do_rs)       ecr <= ec_next;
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
      msh    <= 8'd0;
      byte_q <= 8'd0;
    end else begin
      byte_q <= rd_byte;
      if (load_msh) msh <= byte_q;
      else if (take && in_msg) msh <= {msh[6:0], 1'b0};
    end
  end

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
      bidx       <= 6'd0;
      walk_ph    <= 1'b0;
      col6       <= 1'b0;
      do_rs      <= 1'b0;
      do_clr     <= 1'b1;
      ec_pulse   <= 1'b1;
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
        bidx       <= 6'd0;
        walk_ph    <= 1'b0;
        col6       <= 1'b0;
        do_rs      <= 1'b0;
        do_clr     <= 1'b0;
        ec_pulse   <= 1'b0;
      end else begin
        if (inc_q) len <= len + 6'd1;
        if (commit) begin
          text_open <= 1'b0;
          dirty     <= 1'b1;
        end
        // walk_ph is only set while filling, so the row write does not
        // wait on the state bits.
        if (walk_ph && col6)            row_fill[6]  <= dark_q;
        else if (walk_ph && (wr == brow)) row_fill[wc] <= dark_q;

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
            if (walk_ph && col6) begin
              walk_ph    <= 1'b0;
              col6       <= 1'b0;
              state      <= S_IDLE;
              held_valid <= 1'b1;
              held_row   <= brow;
              need_fill  <= 1'b0;
            end else if (walk_ph) begin
              if (fill_take) fk <= fk + 10'd1;
`ifdef SIM
              if (last_pos && ((fk + {9'd0, fill_take}) != 10'd567))
                $error("codeword walk ended at %0d", fk + {9'd0, fill_take});
`endif
              walk_ph <= 1'b0;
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
                // Placement skips column 6. Paint it, then hold the row.
                col6    <= 1'b1;
                walk_ph <= 1'b0;
              end
            end else if (walking) begin
              func_q  <= is_func;
              dark_q  <= is_func ? func_dark : (bit_v ^ mask_w);
              walk_ph <= 1'b1;
            end
          end
          default: begin
            if (text_open) begin
            end else if (dirty && vblank) begin
              state   <= S_RS;
              phase   <= 4'd0;
              rk      <= 10'd0;
              sh      <= 8'd0;
              bidx    <= 6'd0;
              walk_ph <= 1'b0;
            end else if (need_fill && ec_valid && !held_valid) begin
              state    <= S_FILL;
              right    <= 5'd28;
              vert     <= 5'd0;
              j        <= 1'b0;
              fk       <= 10'd0;
              row_fill <= 29'd0;
              bidx     <= 6'd0;
              walk_ph  <= 1'b0;
              col6     <= 1'b0;
            end
          end
        endcase
        if (load_msh) bidx <= bidx + 6'd1;
        do_rs    <= (state == S_RS) && (phase == 4'd7);
        do_clr   <= arm_clear;
        ec_pulse <= arm_clear || ((state == S_RS) && (phase == 4'd7)) || arm_rot;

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
