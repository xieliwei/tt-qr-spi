/*
 * Copyright (c) 2024 Uri Shaked
 * SPDX-License-Identifier: Apache-2.0
 *
 * SPI QR code generator (version 3-L, up to 40 bytes) with square-wave audio.
 *
 * SPI mode 0: ui_in[0] CS_n, ui_in[1] SCK, ui_in[2] MOSI
 * First byte after CS_n falls is the command:
 *   0x00-0x02  colours, auto-increment: dark, light, background (RRGGBB)
 *   0x08-0x0F  voice periods, auto-increment: 0x08+2v P[10:8], 0x09+2v P[7:0]
 *   0x80       text, up to 40 bytes
 */

`default_nettype none

module tt_um_qr_spi(
  input  wire [7:0] ui_in,    // Dedicated inputs
  output wire [7:0] uo_out,   // Dedicated outputs
  input  wire [7:0] uio_in,   // IOs: Input path
  output wire [7:0] uio_out,  // IOs: Output path
  output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
  input  wire       ena,      // always 1 when the design is powered, so you can ignore it
  input  wire       clk,      // clock
  input  wire       rst_n     // reset_n - low to reset
);

  localparam VOICES   = 4;
  localparam TEXT_LEN = 40;

  // Screen layout: 12 px modules, symbol 29 + quiet zone 2 x 4 = 37 modules
  localparam [9:0] QX0 = 10'd98;   // quiet zone left edge
  localparam [9:0] QY0 = 10'd18;   // quiet zone top edge
  localparam [5:0] QN  = 6'd37;

  // Reset, registered once
  reg rst_s, rst_q;
  always @(posedge clk) begin
    rst_s <= rst_n;
    rst_q <= rst_s;
  end

  // VGA timing
  wire hsync, vsync, video_active;
  wire [9:0] pix_x, pix_y;

  hvsync_generator hvsync_gen(
    .clk(clk),
    .reset(~rst_s),
    .hsync(hsync),
    .vsync(vsync),
    .display_on(video_active),
    .hpos(pix_x),
    .vpos(pix_y)
  );

  // SPI
  wire       spi_valid, spi_first, spi_end;
  wire [7:0] spi_byte;

  spi_slave spi(
    .clk(clk), .rst_n(rst_s),
    .cs_n(ui_in[0]), .sck(ui_in[1]), .mosi(ui_in[2]),
    .byte_valid(spi_valid), .byte_out(spi_byte), .first(spi_first), .cs_rise(spi_end)
  );

  // Register writes
  reg                 text_mode;
  reg  [3:0]          addr;
  reg  [2:0]          col_we;
  reg  [2*VOICES-1:0] aud_we;
  wire [15:0]         addr_1h = 16'd1 << addr;

  wire cmd_valid  = spi_valid & spi_first;
  wire data_valid = spi_valid & ~spi_first;

  always @(posedge clk) begin
    col_we <= 3'b000;
    aud_we <= {(2*VOICES){1'b0}};
    if (!rst_s) begin
      text_mode <= 1'b0;
      addr      <= 4'd0;
    end else if (cmd_valid) begin
      text_mode <= spi_byte[7];
      addr      <= spi_byte[3:0];
    end else if (data_valid && !text_mode) begin
      col_we <= addr_1h[2:0];
      aud_we <= addr_1h[8 +: 2*VOICES];
      addr   <= addr + 4'd1;
    end
  end

  // Colour latches. in_reset covers both sync stages so d is never spi_byte
  // during the first cycle of reset assertion.
  wire       in_reset = !rst_s || !rst_q;
  wire [5:0] col_dark, col_light, col_bg;
  latch #(6) l_dark  (.en(col_we[0] | in_reset), .d(in_reset ? 6'b00_00_00 : spi_byte[5:0]), .q(col_dark));
  latch #(6) l_light (.en(col_we[1] | in_reset), .d(in_reset ? 6'b11_11_11 : spi_byte[5:0]), .q(col_light));
  latch #(6) l_bg    (.en(col_we[2] | in_reset), .d(in_reset ? 6'b00_01_10 : spi_byte[5:0]), .q(col_bg));

  // Module counters
  reg [5:0] qx, qy;
  reg [3:0] sx, sy;
  reg       hact, vact;

  always @(posedge clk) begin
    if (!rst_s) begin
      hact <= 1'b0;
      vact <= 1'b0;
      qx   <= 6'd0;
      qy   <= 6'd0;
      sx   <= 4'd0;
      sy   <= 4'd0;
    end else begin
      if (pix_x == QX0 - 10'd1) begin
        hact <= 1'b1;
        qx   <= 6'd0;
        sx   <= 4'd0;
      end else if (hact) begin
        if (sx == 4'd11) begin
          sx <= 4'd0;
          if (qx == QN - 6'd1) hact <= 1'b0;
          else                 qx   <= qx + 6'd1;
        end else begin
          sx <= sx + 4'd1;
        end
      end
      if (pix_x == 10'd799) begin
        if (pix_y == QY0 - 10'd1) begin
          vact <= 1'b1;
          qy   <= 6'd0;
          sy   <= 4'd0;
        end else if (vact) begin
          if (sy == 4'd11) begin
            sy <= 4'd0;
            if (qy == QN - 6'd1) vact <= 1'b0;
            else                 qy   <= qy + 6'd1;
          end else begin
            sy <= sy + 4'd1;
          end
        end
      end
    end
  end

  wire [5:0] mc = qx - 6'd4;
  wire [5:0] mr = qy - 6'd4;

  // Pixel pipeline
  // A: module position and zone flags
  reg [4:0] a_c, a_r;
  reg       a_act, a_sym, a_quiet;
  always @(posedge clk) begin
    if (!rst_s) begin
      a_c     <= 5'd0;
      a_r     <= 5'd0;
      a_act   <= 1'b0;
      a_sym   <= 1'b0;
      a_quiet <= 1'b0;
    end else begin
      a_c     <= mc[4:0];
      a_r     <= mr[4:0];
      a_act   <= video_active;
      a_sym   <= hact && vact && (mc < 6'd29) && (mr < 6'd29);
      a_quiet <= hact && vact;
    end
  end

  // B: module decode (the encoder registers the bit index)
  wire       r_func, r_fdark, r_mask;
  wire [9:0] r_k;

  qr_render render(
    .r(a_r), .c(a_c),
    .is_func(r_func), .func_dark(r_fdark), .k(r_k), .mask(r_mask)
  );

  reg b_act, b_sym, b_quiet, b_func, b_fdark, b_mask;
  always @(posedge clk) begin
    if (!rst_s) begin
      b_act   <= 1'b0;
      b_sym   <= 1'b0;
      b_quiet <= 1'b0;
      b_func  <= 1'b0;
      b_fdark <= 1'b0;
      b_mask  <= 1'b0;
    end else begin
      b_act   <= a_act;
      b_sym   <= a_sym;
      b_quiet <= a_quiet;
      b_func  <= r_func;
      b_fdark <= r_fdark;
      b_mask  <= r_mask;
    end
  end

  // C: codeword bit read (registered in the encoder)
  wire qr_bit;
  wire vblank = pix_y >= 10'd480;

  qr_encoder #(.MAX_LEN(TEXT_LEN)) enc(
    .clk(clk), .rst_n(rst_s), .rst_q(rst_q),
    .wr_start(cmd_valid & spi_byte[7]),
    .wr_valid(data_valid & text_mode),
    .wr_byte(spi_byte),
    .commit(spi_end & text_mode),
    .vblank(vblank),
    .rd_k(r_k),
    .rd_bit(qr_bit)
  );

  reg c_act, c_sym, c_quiet, c_func, c_fdark, c_mask;
  always @(posedge clk) begin
    if (!rst_s) begin
      c_act   <= 1'b0;
      c_sym   <= 1'b0;
      c_quiet <= 1'b0;
      c_func  <= 1'b0;
      c_fdark <= 1'b0;
      c_mask  <= 1'b0;
    end else begin
      c_act   <= b_act;
      c_sym   <= b_sym;
      c_quiet <= b_quiet;
      c_func  <= b_func;
      c_fdark <= b_fdark;
      c_mask  <= b_mask;
    end
  end

  // D: colour
  wire dark = c_func ? c_fdark : (qr_bit ^ c_mask);

  reg [5:0] rgb;
  always @(posedge clk) begin
    if (!rst_s || !c_act)        rgb <= 6'd0;
    else if (c_sym && dark)      rgb <= col_dark;
    else if (c_quiet)            rgb <= col_light;
    else                         rgb <= col_bg;
  end

  // Syncs delayed to match the pixel pipeline (idle = inactive high)
  reg [2:0] hsync_d, vsync_d;
  always @(posedge clk) begin
    if (!rst_s) begin
      hsync_d <= 3'b111;
      vsync_d <= 3'b111;
    end else begin
      hsync_d <= {hsync_d[1:0], hsync};
      vsync_d <= {vsync_d[1:0], vsync};
    end
  end
  wire hsync_q = hsync_d[2];
  wire vsync_q = vsync_d[2];

  wire [1:0] R = rgb[5:4];
  wire [1:0] G = rgb[3:2];
  wire [1:0] B = rgb[1:0];

  // TinyVGA PMOD
  assign uo_out = {hsync_q, B[0], G[0], R[0], vsync_q, B[1], G[1], R[1]};

  // Audio on uio[7]
  wire audio_out;

  audio #(.VOICES(VOICES)) synth(
    .clk(clk), .rst_n(rst_s), .rst_q(rst_q),
    .tick(pix_x[6:0] == 7'd0),
    .wr_gate(aud_we), .wr_data(spi_byte),
    .out(audio_out)
  );

  assign uio_out = {audio_out, 7'd0};
  assign uio_oe  = 8'b1000_0000;

  wire _unused_ok = &{ena, ui_in[7:3], uio_in, addr_1h, mc[5], mr[5]};

endmodule
