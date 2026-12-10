`default_nettype none

// QR version 1 renderer. 21x21 modules of 16x16 px at (160, 80), 4-module
// quiet zone, mask 0.
module qr_render (
    input  wire [9:0]   pix_x,
    input  wire [9:0]   pix_y,
    output wire [7:0]   k,
    input  wire         data_bit,
    output wire         in_qr,
    output wire         in_quiet,
    output reg          dark
);
  // Format information: ECC L, mask 0
  localparam [14:0] FORMAT = 15'h77c4;

  wire _unused = &{pix_x[3:0], pix_y[3:0]};
  wire [5:0] gx = pix_x[9:4];
  wire [5:0] gy = pix_y[9:4];
  wire [5:0] mx = gx - 6'd10;
  wire [5:0] my = gy - 6'd5;
  wire [4:0] c  = mx[4:0];
  wire [4:0] r  = my[4:0];

  assign in_qr    = (mx < 6'd21) && (my < 6'd21);
  assign in_quiet = (gx >= 6'd6) && (gx <= 6'd34) && (gy >= 6'd1) && (gy <= 6'd29);

  // Finder patterns and separators
  wire       f_tl = (r < 5'd8)   && (c < 5'd8);
  wire       f_tr = (r < 5'd8)   && (c >= 5'd13);
  wire       f_bl = (r >= 5'd13) && (c < 5'd8);
  wire [4:0] r_flip = 5'd20 - r;
  wire [4:0] c_flip = 5'd20 - c;
  wire [2:0] lr = f_bl ? r_flip[2:0] : r[2:0];
  wire [2:0] lc = f_tr ? c_flip[2:0] : c[2:0];
  wire       f_ring = (lr == 3'd0) || (lr == 3'd6) || (lc == 3'd0) || (lc == 3'd6);
  wire       f_core = (lr >= 3'd2) && (lr <= 3'd4) && (lc >= 3'd2) && (lc <= 3'd4);
  wire       f_dark = (lr != 3'd7) && (lc != 3'd7) && (f_ring || f_core);

  // Format information
  reg       is_fmt;
  reg [3:0] fi;
  always @* begin
    is_fmt = 1'b1;
    fi     = 4'd0;
    if (c == 5'd8 && r <= 5'd8 && r != 5'd6)      fi = (r < 5'd6) ? r[3:0] : r[3:0] - 4'd1;
    else if (r == 5'd8 && c <= 5'd7 && c != 5'd6) fi = (c == 5'd7) ? 4'd8 : 4'd14 - c[3:0];
    else if (r == 5'd8 && c >= 5'd13)             fi = c_flip[3:0];
    else if (c == 5'd8 && r >= 5'd14)             fi = r[3:0] - 4'd6;
    else                                          is_fmt = 1'b0;
  end

  // Data module bit index
  reg  [3:0] j;
  reg        left;
  reg  [4:0] s;
  reg  [7:0] base;
  always @* begin
    if (c >= 5'd7) begin
      j    = c_flip[4:1];
      left = c[0];
    end else begin
      j    = 4'd7 + ((4'd5 - c[3:0]) >> 1);
      left = ~c[0];
    end
    if (j <= 4'd3) begin
      s    = j[0] ? r - 5'd9 : r_flip;
      base = {2'b00, j[1:0], 4'b0000} + {3'b000, j[1:0], 3'b000};  // 24*j
    end else if (j == 4'd4) begin
      s    = r_flip - ((r < 5'd6) ? 5'd1 : 5'd0);
      base = 8'd96;
    end else if (j == 4'd5) begin
      s    = r - ((r > 5'd6) ? 5'd1 : 5'd0);
      base = 8'd136;
    end else begin
      s    = j[0] ? r - 5'd9 : 5'd12 - r;
      base = 8'd176 + {2'b00, j[1:0] - 2'd2, 3'b000};     // 176 + 8*(j-6)
    end
  end
  assign k = base + {2'b00, s, 1'b0} + {7'd0, left};
  wire mask = ~(r[0] ^ c[0]);

  always @* begin
    if (f_tl || f_tr || f_bl)            dark = f_dark;
    else if (r == 5'd13 && c == 5'd8)    dark = 1'b1;          // dark module
    else if (is_fmt)                     dark = FORMAT[fi];
    else if (r == 5'd6)                  dark = ~c[0];         // timing
    else if (c == 5'd6)                  dark = ~r[0];
    else                                 dark = data_bit ^ mask;
  end
endmodule
