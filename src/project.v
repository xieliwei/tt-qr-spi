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
  input  wire [7:0] ui_in,
  output wire [7:0] uo_out,
  input  wire [7:0] uio_in,
  output wire [7:0] uio_out,
  output wire [7:0] uio_oe,
  input  wire       ena,
  input  wire       clk,
  input  wire       rst_n
);

  localparam VOICES   = 1;
  localparam TEXT_LEN = 40;

  localparam [9:0] QX0 = 10'd98;
  localparam [9:0] QY0 = 10'd18;
  localparam [5:0] QN  = 6'd37;

  reg rst_s, rst_q;
  always @(posedge clk) begin
    rst_s <= rst_n;
    rst_q <= rst_s;
  end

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

  wire       spi_valid, spi_first, spi_end;
  wire [7:0] spi_byte;

  spi_slave spi(
    .clk(clk), .rst_n(rst_s),
    .cs_n(ui_in[0]), .sck(ui_in[1]), .mosi(ui_in[2]),
    .byte_valid(spi_valid), .byte_out(spi_byte), .first(spi_first), .cs_rise(spi_end)
  );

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

  wire       rst_d = !rst_s || !rst_q;
  wire [5:0] col_dark, col_light, col_bg;
  latch #(6) l_dark  (.en(col_we[0] | ~rst_s), .d(rst_d ? 6'b00_00_00 : spi_byte[5:0]), .q(col_dark));
  latch #(6) l_light (.en(col_we[1] | ~rst_s), .d(rst_d ? 6'b11_11_11 : spi_byte[5:0]), .q(col_light));
  latch #(6) l_bg    (.en(col_we[2] | ~rst_s), .d(rst_d ? 6'b00_01_10 : spi_byte[5:0]), .q(col_bg));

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

  wire vblank = pix_y >= 10'd480;
  wire sym_bit;
  wire sym   = hact && vact && (qx >= 6'd4) && (qx < 6'd33) && (qy >= 6'd4) && (qy < 6'd33);
  wire quiet = hact && vact;

  qr_encoder #(.MAX_LEN(TEXT_LEN)) enc(
    .clk(clk), .rst_n(rst_s), .rst_q(rst_q),
    .wr_start(cmd_valid & spi_byte[7]),
    .wr_valid(data_valid & text_mode),
    .wr_byte(spi_byte),
    .commit(spi_end & text_mode),
    .vblank(vblank),
    .pix_x(pix_x), .qx(qx), .qy(qy), .sx(sx), .sy(sy),
    .sym_bit(sym_bit)
  );

  reg [2:0] p_act, p_sym, p_quiet, p_bit;
  always @(posedge clk) begin
    if (!rst_s) begin
      p_act   <= 3'd0;
      p_sym   <= 3'd0;
      p_quiet <= 3'd0;
      p_bit   <= 3'd0;
    end else begin
      p_act   <= {p_act[1:0], video_active};
      p_sym   <= {p_sym[1:0], sym};
      p_quiet <= {p_quiet[1:0], quiet};
      p_bit   <= {p_bit[1:0], sym_bit};
    end
  end

  reg [5:0] rgb;
  always @(posedge clk) begin
    if (!p_act[2])                 rgb <= 6'd0;
    else if (p_sym[2] && p_bit[2]) rgb <= col_dark;
    else if (p_quiet[2])           rgb <= col_light;
    else                           rgb <= col_bg;
  end

  // These flops have no other reset. In the gate netlist they power up X
  // and that X is still on uo_out when the first frame is sampled.
  reg [2:0] hsync_d, vsync_d;
  always @(posedge clk) begin
    if (!rst_s) begin
      hsync_d <= 3'd0;
      vsync_d <= 3'd0;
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

  assign uo_out = {hsync_q, B[0], G[0], R[0], vsync_q, B[1], G[1], R[1]};

  wire audio_out;

  audio #(.VOICES(VOICES)) synth(
    .clk(clk), .rst_n(rst_s), .rst_q(rst_q),
    .tick(pix_x[6:0] == 7'd0),
    .wr_gate(aud_we), .wr_data(spi_byte),
    .out(audio_out)
  );

  assign uio_out = {audio_out, 7'd0};
  assign uio_oe  = 8'b1000_0000;

  wire _unused_ok = &{ena, ui_in[7:3], uio_in, addr_1h};

endmodule
