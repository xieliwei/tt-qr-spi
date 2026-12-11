`default_nettype none

// QR version 3 function patterns (29 x 29), mask 0.
// Data bits are not decoded here. The encoder walks placement order and
// shifts them out one bit at a time.
module qr_render (
    input  wire [4:0] r,
    input  wire [4:0] c,
    output reg        is_func,
    output reg        func_dark,
    output wire       mask
);
  // Format information: ECC L, mask 0
  localparam [14:0] FORMAT = 15'h77c4;

  // Finder patterns and separators
  wire       f_tl = (r < 5'd8)   && (c < 5'd8);
  wire       f_tr = (r < 5'd8)   && (c >= 5'd21);
  wire       f_bl = (r >= 5'd21) && (c < 5'd8);
  wire [4:0] r_flip = 5'd28 - r;
  wire [4:0] c_flip = 5'd28 - c;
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
    else if (r == 5'd8 && c >= 5'd21)             fi = c_flip[3:0];
    else if (c == 5'd8 && r >= 5'd22)             fi = r[3:0] - 4'd14;
    else                                          is_fmt = 1'b0;
  end

  // Alignment pattern, centre (22, 22)
  wire a_in   = (r >= 5'd20) && (r <= 5'd24) && (c >= 5'd20) && (c <= 5'd24);
  wire a_dark = (r == 5'd20) || (r == 5'd24) || (c == 5'd20) || (c == 5'd24) || (r == 5'd22 && c == 5'd22);

  always @* begin
    is_func   = 1'b1;
    func_dark = 1'b0;
    if (f_tl || f_tr || f_bl)          func_dark = f_dark;
    else if (r == 5'd21 && c == 5'd8)  func_dark = 1'b1;
    else if (is_fmt)                   func_dark = FORMAT[fi];
    else if (a_in)                     func_dark = a_dark;
    else if (r == 5'd6)                func_dark = ~c[0];
    else if (c == 5'd6)                func_dark = ~r[0];
    else                               is_func   = 1'b0;
  end

  assign mask = ~(r[0] ^ c[0]);
endmodule
