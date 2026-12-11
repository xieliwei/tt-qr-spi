`default_nettype none

// QR version 3-L, byte mode.
//
// Text stays in latches. Reed-Solomon runs in vertical blank after a commit.
// Placement then walks one module at a time: classify, paint, write. The
// finished symbol row, function pattern and mask included, sits in row_disp.
// VGA only shifts that row. The pattern logic is not on the scan-out path.
//
// One row is about 2.4k clocks. A 25.175 MHz frame is about 420k clocks, and
// the beam spends 9.6k clocks on each module row, so the next row is ready
// before it is scanned.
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
  localparam S_FILL = 2'd2;
  localparam S_BAKE = 2'd3;

  // ECC L, mask 0. Bit 0 is format bit 0.
  localparam [14:0] FORMAT = 15'h77c4;

  generate
    if (MAX_LEN != 40) begin : g_len
      illegal_max_len must_be_40();
    end
  endgenerate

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

  (* fsm_encoding = "none" *)
  reg [1:0]  state;
  reg [3:0]  phase;
  reg [1:0]  fph;
  reg [9:0]  rk, fk;
  reg [7:0]  sh, msh, byte_q;
  reg [5:0]  bidx;
  (* keep *) reg do_rs0, do_rs1;
  reg        ec_pulse;
  reg [4:0]  right, vert;
  reg        j;
  reg        dirty, ec_valid, need_fill, held_valid;
  reg [4:0]  brow, held_row, bake_c;
  reg [4:0]  dr, dc;
  reg        c_finder, c_fdark, c_darkmod, c_fmt, c_align, c_adark, c_tim, c_tdark, c_mask;
  reg [3:0]  c_fi;
  reg        d_func, d_dark, d_mask, bit_hold;
  reg [28:0] row_fill, row_disp;
  reg [ECBITS-1:0] ecr;

  wire [9:0] k         = (state == S_RS) ? rk : fk;
  wire [9:0] end_chars = {1'b0, len, 3'b000} + 10'd12;
  wire [9:0] kk        = k - 10'd12;
  wire       in_msg    = (k >= 10'd12) && (k < end_chars);
  wire       in_ec     = (k >= 10'd440) && (k < 10'd560);

  wire [5:0] rp1 = {1'b0, right} + 6'd1;
  wire       up  = ~rp1[1];
  wire [4:0] wc  = right - {4'b0, j};
  wire [4:0] wr  = up ? (5'd28 - vert) : vert;
  wire       last_pos = (right == 5'd1) && (vert == 5'd28) && (j == 1'b1);

  // Same byte select as the netlist that placed. bidx is a flop, so this
  // chain does not include the state bit. A wide mux tree missed placement
  // by 22 cells.
  reg [7:0] rd_byte;
  integer   ii;
  always @* begin
    rd_byte = 8'h00;
    for (ii = 0; ii < MAX_LEN; ii = ii + 1)
      if (bidx == ii[5:0]) rd_byte = chars[8*(MAX_LEN-1-ii) +: 8];
  end

  wire [7:0] len8    = {2'b00, len};
  wire [7:0] pad     = k[3] ^ len[0] ? 8'h11 : 8'hEC;
  wire [2:0] len_idx = 3'd3 - k[2:0];
  wire [2:0] pad_idx = ~k[2:0];
  wire       load_msh = (k == 10'd11) || (in_msg && (kk[2:0] == 3'd7) && ((k + 10'd1) < end_chars));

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
  wire ec_clk;
  clock_gate ec_cg (.clk(clk), .en(ec_pulse), .gclk(ec_clk));
  wire [ECBITS-1:0] ec_rot_v = {ecr[ECBITS-2:0], ecr[ECBITS-1]};
  always @(posedge ec_clk) begin
    if (!rst_n || ec_clr) ecr <= {ECBITS{1'b0}};
    else if (rs_now) begin
      ecr[59:0]   <= ec_next[59:0];
      ecr[119:60] <= ec_next[119:60];
    end else begin
      ecr[59:0]   <= {ecr[58:0], ec_rot_v[0]};
      ecr[119:60] <= {ecr[118:60], ecr[59]};
    end
  end

  wire       finder, finder_dark, dark_mod, is_fmt, align, align_dark, timing, timing_dark, mask_w;
  wire [3:0] fi;
  qr_render dec (
      .r(dr), .c(dc),
      .finder(finder), .finder_dark(finder_dark), .dark_mod(dark_mod),
      .is_fmt(is_fmt), .fi(fi),
      .align(align), .align_dark(align_dark),
      .timing(timing), .timing_dark(timing_dark),
      .mask(mask_w)
  );

  reg paint_func, paint_dark;
  always @* begin
    paint_func = 1'b1;
    paint_dark = 1'b0;
    if (c_finder)       paint_dark = c_fdark;
    else if (c_darkmod) paint_dark = 1'b1;
    else if (c_fmt)     paint_dark = FORMAT[c_fi];
    else if (c_align)   paint_dark = c_adark;
    else if (c_tim)     paint_dark = c_tdark;
    else                paint_func = 1'b0;
  end

  wire [5:0] show_r6 = qy - 6'd4;
  wire [4:0] show_r  = show_r6[4:0];
  wire grab = (pix_x == 10'd0) && (sy == 4'd0) && (qy >= 6'd4) && (qy < 6'd33)
              && held_valid && (held_row == show_r);
  wire sym_col   = (qx >= 6'd4) && (qx < 6'd33);
  wire shift_col = sym_col && (sx == 4'd11);

  always @(posedge clk) begin
    if (!rst_n) row_disp <= 29'd0;
    else if (grab) row_disp <= row_fill;
    else if (shift_col) row_disp <= {row_disp[0], row_disp[28:1]};
  end
  assign sym_bit = row_disp[0];

  always @(posedge clk) begin
    if (!rst_n) byte_q <= 8'd0;
    else        byte_q <= rd_byte;
  end

  wire arm_rs  = (state == S_IDLE) && !text_open && dirty && vblank;
  wire arm_upd = (state == S_RS) && (phase == 4'd7);
  wire arm_rot = (state == S_FILL) && (fph == 2'd2) && !paint_func && in_ec;

  always @(posedge clk) begin
    if (!rst_n) begin
      len        <= DEFAULT_LEN;
      we_q       <= 1'b0;
      inc_q      <= 1'b0;
      text_open  <= 1'b0;
      state      <= S_IDLE;
      phase      <= 4'd0;
      fph        <= 2'd0;
      rk         <= 10'd0;
      fk         <= 10'd0;
      sh         <= 8'd0;
      msh        <= 8'd0;
      bidx       <= 6'd0;
      do_rs0     <= 1'b0;
      do_rs1     <= 1'b0;
      ec_pulse   <= 1'b1;
      right      <= 5'd0;
      vert       <= 5'd0;
      j          <= 1'b0;
      dirty      <= 1'b1;
      ec_valid   <= 1'b0;
      need_fill  <= 1'b0;
      held_valid <= 1'b0;
      brow       <= 5'd0;
      held_row   <= 5'd0;
      bake_c     <= 5'd0;
      dr         <= 5'd0;
      dc         <= 5'd0;
      c_finder   <= 1'b0;
      c_fdark    <= 1'b0;
      c_darkmod  <= 1'b0;
      c_fmt      <= 1'b0;
      c_fi       <= 4'd0;
      c_align    <= 1'b0;
      c_adark    <= 1'b0;
      c_tim      <= 1'b0;
      c_tdark    <= 1'b0;
      c_mask     <= 1'b0;
      d_func     <= 1'b0;
      d_dark     <= 1'b0;
      d_mask     <= 1'b0;
      bit_hold   <= 1'b0;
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
        bidx       <= 6'd0;
        fph        <= 2'd0;
        do_rs0     <= 1'b0;
        do_rs1     <= 1'b0;
        ec_pulse   <= 1'b0;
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
              if (load_msh) begin
                msh  <= byte_q;
                bidx <= bidx + 6'd1;
              end else if (in_msg) begin
                msh <= {msh[6:0], 1'b0};
              end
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
            case (fph)
              2'd0: begin
                dr  <= wr;
                dc  <= wc;
                fph <= 2'd1;
              end
              2'd1: begin
                c_finder  <= finder;
                c_fdark   <= finder_dark;
                c_darkmod <= dark_mod;
                c_fmt     <= is_fmt;
                c_fi      <= fi;
                c_align   <= align;
                c_adark   <= align_dark;
                c_tim     <= timing;
                c_tdark   <= timing_dark;
                c_mask    <= mask_w;
                fph       <= 2'd2;
              end
              2'd2: begin
                d_func   <= paint_func;
                d_dark   <= paint_dark;
                d_mask   <= c_mask;
                bit_hold <= bit_v;
                fph      <= 2'd3;
              end
              default: begin
                if (!d_func && (dr == brow)) row_fill[dc] <= bit_hold ^ d_mask;
                if (!d_func) begin
                  fk <= fk + 10'd1;
                  if (load_msh) begin
                    msh  <= byte_q;
                    bidx <= bidx + 6'd1;
                  end else if (in_msg) begin
                    msh <= {msh[6:0], 1'b0};
                  end
                end
`ifdef SIM
                if (last_pos && (fk + {9'd0, ~d_func} != 10'd567))
                  $error("codeword walk ended at %0d func %b", fk, d_func);
`endif
                if (j == 1'b0) begin
                  j   <= 1'b1;
                  fph <= 2'd0;
                end else if (vert != 5'd28) begin
                  j    <= 1'b0;
                  vert <= vert + 5'd1;
                  fph  <= 2'd0;
                end else if (!last_pos) begin
                  j    <= 1'b0;
                  vert <= 5'd0;
                  fph  <= 2'd0;
                  if (right == 5'd8) right <= 5'd5;
                  else               right <= right - 5'd2;
                end else begin
                  state  <= S_BAKE;
                  fph    <= 2'd0;
                  bake_c <= 5'd0;
                end
              end
            endcase
          end
          S_BAKE: begin
            case (fph)
              2'd0: begin
                dr  <= brow;
                dc  <= bake_c;
                fph <= 2'd1;
              end
              2'd1: begin
                c_finder  <= finder;
                c_fdark   <= finder_dark;
                c_darkmod <= dark_mod;
                c_fmt     <= is_fmt;
                c_fi      <= fi;
                c_align   <= align;
                c_adark   <= align_dark;
                c_tim     <= timing;
                c_tdark   <= timing_dark;
                c_mask    <= mask_w;
                fph       <= 2'd2;
              end
              2'd2: begin
                d_func <= paint_func;
                d_dark <= paint_dark;
                fph    <= 2'd3;
              end
              default: begin
                if (d_func) row_fill[dc] <= d_dark;
                fph <= 2'd0;
                if (bake_c == 5'd28) begin
                  state      <= S_IDLE;
                  held_valid <= 1'b1;
                  held_row   <= brow;
                  need_fill  <= 1'b0;
                end else begin
                  bake_c <= bake_c + 5'd1;
                end
              end
            endcase
          end
          default: begin
            if (text_open) begin
            end else if (dirty && vblank) begin
              state  <= S_RS;
              phase  <= 4'd0;
              rk     <= 10'd0;
              sh     <= 8'd0;
              bidx   <= 6'd0;
              fph    <= 2'd0;
              do_rs0 <= 1'b0;
              do_rs1 <= 1'b0;
            end else if (need_fill && ec_valid && !held_valid) begin
              state    <= S_FILL;
              right    <= 5'd28;
              vert     <= 5'd0;
              j        <= 1'b0;
              fk       <= 10'd0;
              row_fill <= 29'd0;
              bidx     <= 6'd0;
              fph      <= 2'd0;
              sh       <= 8'd0;
              msh      <= 8'd0;
            end
          end
        endcase

        do_rs0   <= (state == S_RS) && (phase == 4'd7);
        do_rs1   <= (state == S_RS) && (phase == 4'd7);
        ec_pulse <= arm_rs || arm_upd || arm_rot;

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
