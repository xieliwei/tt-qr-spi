`default_nettype none

// QR version 3 function-pattern class bits (29 x 29), mask 0.
// The comparisons are parallel. The format-bit mux is not in this cloud:
// the encoder registers these flags and paints the module on the next clock.
module qr_render (
    input  wire [4:0] r,
    input  wire [4:0] c,
    output wire       finder,
    output wire       finder_dark,
    output wire       dark_mod,
    output wire       is_fmt,
    output wire [3:0] fi,
    output wire       align,
    output wire       align_dark,
    output wire       timing,
    output wire       timing_dark,
    output wire       mask
);
  wire       f_tl = (r < 5'd8)  && (c < 5'd8);
  wire       f_tr = (r < 5'd8)  && (c >= 5'd21);
  wire       f_bl = (r >= 5'd21) && (c < 5'd8);
  wire [4:0] r_flip = 5'd28 - r;
  wire [4:0] c_flip = 5'd28 - c;
  wire [2:0] lr = f_bl ? r_flip[2:0] : r[2:0];
  wire [2:0] lc = f_tr ? c_flip[2:0] : c[2:0];
  wire       f_ring = (lr == 3'd0) || (lr == 3'd6) || (lc == 3'd0) || (lc == 3'd6);
  wire       f_core = (lr >= 3'd2) && (lr <= 3'd4) && (lc >= 3'd2) && (lc <= 3'd4);

  assign finder      = f_tl || f_tr || f_bl;
  assign finder_dark = (lr != 3'd7) && (lc != 3'd7) && (f_ring || f_core);

  wire fmt_a = (c == 5'd8) && (r <= 5'd8) && (r != 5'd6);
  wire fmt_b = (r == 5'd8) && (c <= 5'd7) && (c != 5'd6);
  wire fmt_c = (r == 5'd8) && (c >= 5'd21);
  wire fmt_d = (c == 5'd8) && (r >= 5'd22);
  wire [3:0] fi_a = (r < 5'd6) ? r[3:0] : (r[3:0] - 4'd1);
  wire [3:0] fi_b = (c == 5'd7) ? 4'd8 : (4'd14 - c[3:0]);
  wire [3:0] fi_c = c_flip[3:0];
  wire [3:0] fi_d = r[3:0] - 4'd14;

  assign is_fmt = fmt_a | fmt_b | fmt_c | fmt_d;
  assign fi     = fmt_a ? fi_a : fmt_b ? fi_b : fmt_c ? fi_c : fi_d;

  assign dark_mod    = (r == 5'd21) && (c == 5'd8);
  assign align       = (r >= 5'd20) && (r <= 5'd24) && (c >= 5'd20) && (c <= 5'd24);
  assign align_dark  = (r == 5'd20) || (r == 5'd24) || (c == 5'd20) || (c == 5'd24)
                    || ((r == 5'd22) && (c == 5'd22));
  assign timing      = (r == 5'd6) || (c == 5'd6);
  assign timing_dark = (r == 5'd6) ? ~c[0] : ~r[0];
  assign mask        = ~(r[0] ^ c[0]);
endmodule
