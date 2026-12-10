`default_nettype none

// QR version 3 module decode (29 x 29), mask 0.
// is_func: module is a function pattern with value func_dark.
// Otherwise the module shows codeword stream bit k XOR mask.
// k is one clock behind r/c: the column group is registered, then the
// row map and base add are combinational into the caller's k register.
module qr_render (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [4:0] r,
    input  wire [4:0] c,
    output reg        is_func,
    output reg        func_dark,
    output reg  [9:0] k,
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

  // Data module bit index. Column group is registered so a_c does not
  // walk the row map and the base adder in the same cycle.
  reg  [3:0] j_c;
  reg        left_c;
  reg  [3:0] j_q;
  reg        left_q;
  reg  [4:0] r_q;
  always @* begin
    if (c >= 5'd7) begin
      j_c    = c_flip[4:1];
      left_c = c[0];
    end else begin
      j_c    = 4'd11 + ((4'd5 - c[3:0]) >> 1);
      left_c = ~c[0];
    end
  end
  always @(posedge clk) begin
    if (!rst_n) begin
      j_q    <= 4'd0;
      left_q <= 1'b0;
      r_q    <= 5'd0;
    end else begin
      j_q    <= j_c;
      left_q <= left_c;
      r_q    <= r;
    end
  end

  reg  [5:0] s;
  reg  [4:0] t;
  reg  [9:0] base;
  wire [4:0] rq_flip = 5'd28 - r_q;
  wire       up = ~j_q[0];
  always @* begin
    t = 5'd0;
    if (j_q <= 4'd1) begin
      t = up ? rq_flip : r_q - 5'd9;
      s = {t, left_q};
    end else if (j_q <= 4'd3) begin
      if (up) t = (r_q >= 5'd25) ? rq_flip : 5'd23 - r_q;
      else    t = (r_q <= 5'd19) ? r_q - 5'd9 : r_q - 5'd14;
      s = {t, left_q};
    end else if (j_q == 4'd4) begin
      if (r_q >= 5'd25)      s = {rq_flip, left_q};
      else if (r_q >= 5'd20) s = 6'd8 + {1'b0, 5'd24 - r_q};
      else if (r_q >= 5'd7)  s = 6'd13 + {5'd19 - r_q, left_q};
      else                   s = 6'd39 + {5'd5 - r_q, left_q};
    end else if (j_q <= 4'd9) begin
      t = up ? rq_flip - ((r_q < 5'd6) ? 5'd1 : 5'd0) : r_q - ((r_q > 5'd6) ? 5'd1 : 5'd0);
      s = {t, left_q};
    end else begin
      t = up ? 5'd20 - r_q : r_q - 5'd9;
      s = {t, left_q};
    end
    case (j_q)
      4'd0:    base = 10'd0;
      4'd1:    base = 10'd40;
      4'd2:    base = 10'd80;
      4'd3:    base = 10'd110;
      4'd4:    base = 10'd140;
      4'd5:    base = 10'd191;
      4'd6:    base = 10'd247;
      4'd7:    base = 10'd303;
      4'd8:    base = 10'd359;
      4'd9:    base = 10'd415;
      4'd10:   base = 10'd471;
      4'd11:   base = 10'd495;
      4'd12:   base = 10'd519;
      default: base = 10'd543;
    endcase
    k = base + {4'd0, s};
  end

  assign mask = ~(r[0] ^ c[0]);
endmodule
