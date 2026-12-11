`default_nettype none

// QR version 3-L, byte mode. Text store and Reed-Solomon encoder.
//
// Text stays in latches. The codeword is not a parallel bit mux: one byte is
// loaded into an 8-bit shifter, and the bit shown to the row builder is the
// shifter's top flip-flop. The builder walks placement order into a 29-bit
// row. VGA rotates that row once per symbol column; 29 columns bring it
// back for the next scanline. The walk uses the pixel pattern decoder
// during horizontal blank.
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
    input  wire       mod_func,
    output wire       walk_en,
    output wire [4:0] walk_r,
    output wire [4:0] walk_c,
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

  // Binary encoding. One-hot added a third flop and put S_RS on the byte-mux select.
  (* fsm_encoding = "none" *)
  reg [1:0]  state;
  reg [3:0]  phase;
  reg [9:0]  rk, fk;
  reg [7:0]  sh, msh;
  // Which text byte the shifter loads next. A flop, so the byte mux does not
  // wait on the k comparator.
  reg [5:0]  bidx;
  // Walk is two cycles: decode, then use the registered function bit.
  // func_q is a datapath pipe. It is written the cycle before walk_ph is
  // read, and walk_ph resets to 0, so func_q has no reset pin.
  reg        walk_ph;
  reg        func_q;
  // phase==8 is known one cycle ahead (phase==7). Two copies so the EC
  // write-select is not one net into all 120 flops. keep stops a merge.
  (* keep *) reg do_rs0, do_rs1;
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

  // Walk only in horizontal blank so the pixel pattern decoder can be reused.
  // Decode on one blank cycle, write the row on the next. The function bit
  // is then a flop, and the row flops are not on the decoder.
  wire walking   = (state == S_FILL) && (pix_x >= 10'd640);
  wire consume   = (state == S_FILL) && walk_ph;
  wire fill_take = consume && !func_q;
  assign walk_en = walking && !walk_ph;
  assign walk_r  = wr;
  assign walk_c  = wc;
  wire take      = rs_take || fill_take;
  wire ec_rot    = fill_take && in_ec;
  wire last_pos  = (right == 5'd1) && (vert == 5'd28) && (j == 1'b1);

  // Next message byte, loaded on the clock before its first bit is used.
  wire load_msh = take && ((k == 10'd11) || (in_msg && (kk[2:0] == 3'd7) && ((k + 10'd1) < end_chars)));

  // Balanced OR tree. The old loop was a 40-deep priority mux on the same
  // cycle as the state bit, which is the max_ss path into msh.
  wire [39:0] hit;
  wire [7:0]  t0 [0:63];
  wire [7:0]  t1 [0:31];
  wire [7:0]  t2 [0:15];
  wire [7:0]  t3 [0:7];
  wire [7:0]  t4 [0:3];
  wire [7:0]  t5 [0:1];
  wire [7:0]  rd_byte = t5[0] | t5[1];
  generate
    for (gi = 0; gi < 40; gi = gi + 1) begin : g_hit
      assign hit[gi] = (bidx == gi[5:0]);
      assign t0[gi]  = hit[gi] ? chars[8*(MAX_LEN-1-gi) +: 8] : 8'h00;
    end
    for (gi = 40; gi < 64; gi = gi + 1) begin : g_pad
      assign t0[gi] = 8'h00;
    end
    for (gi = 0; gi < 32; gi = gi + 1) begin : g_t1
      assign t1[gi] = t0[2*gi] | t0[2*gi+1];
    end
    for (gi = 0; gi < 16; gi = gi + 1) begin : g_t2
      assign t2[gi] = t1[2*gi] | t1[2*gi+1];
    end
    for (gi = 0; gi < 8; gi = gi + 1) begin : g_t3
      assign t3[gi] = t2[2*gi] | t2[2*gi+1];
    end
    for (gi = 0; gi < 4; gi = gi + 1) begin : g_t4
      assign t4[gi] = t3[2*gi] | t3[2*gi+1];
    end
    for (gi = 0; gi < 2; gi = gi + 1) begin : g_t5
      assign t5[gi] = t4[2*gi] | t4[2*gi+1];
    end
  endgenerate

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

  wire ec_clr = (state == S_RS) && (phase == 4'd0) && (rk == 10'd0);
  wire rs_now = do_rs0 | do_rs1;
  wire ec_en  = ~rst_n || ec_clr || rs_now || ec_rot;
  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(ec_en), .gclk(ec_clk));
  wire [ECBITS-1:0] ec_rot_v = {ecr[ECBITS-2:0], ecr[ECBITS-1]};
  always @(posedge ec_clk) begin
    if (!rst_n || ec_clr) ecr <= {ECBITS{1'b0}};
    else begin
      // Each select drives half the register. Both flops carry the same bit.
      ecr[59:0]    <= do_rs0 ? ec_next[59:0]    : {ecr[58:0], ec_rot_v[0]};
      ecr[119:60]  <= do_rs1 ? ec_next[119:60]  : {ecr[118:60], ecr[59]};
    end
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
    if (!rst_n) msh <= 8'd0;
    else if (load_msh) msh <= rd_byte;
    else if (take && in_msg) msh <= {msh[6:0], 1'b0};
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
      do_rs0     <= 1'b0;
      do_rs1     <= 1'b0;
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
        do_rs0     <= 1'b0;
        do_rs1     <= 1'b0;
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
            if (walk_ph) begin
              if (fill_take && (wr == brow)) row_fill[wc] <= bit_v;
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
                state      <= S_IDLE;
                held_valid <= 1'b1;
                held_row   <= brow;
                need_fill  <= 1'b0;
              end
            end else if (walking) begin
              func_q  <= mod_func;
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
            end
          end
        endcase
        if (load_msh) bidx <= bidx + 6'd1;
        do_rs0 <= (state == S_RS) && (phase == 4'd7);
        do_rs1 <= (state == S_RS) && (phase == 4'd7);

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
