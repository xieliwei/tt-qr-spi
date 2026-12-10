`default_nettype none

// Square-wave synth. VOICES > 1: voices mixed by a first-order sigma-delta.
// Voice frequency: f = 7 * f_clk / (1600 * (P + 1)), P = 0 is off.
// Counters advance on tick (clock enable), not a gated clock, so reset is
// visible every cycle and the mixer path stays in the clk domain.
module audio #(
    parameter VOICES = 2
) (
    input  wire                clk,
    input  wire                rst_n,
    input  wire                rst_q,    // rst_n delayed by one clock
    input  wire                tick,     // counter enable, 7 per video line
    input  wire [2*VOICES-1:0] wr_gate,  // {P[7:0], P[10:8]} gate per voice
    input  wire [7:0]          wr_data,
    output reg                 out
);
  // in_reset covers both sync stages so period latches never sample wr_data
  // during the first cycle of reset assertion.
  wire       in_reset = !rst_n || !rst_q;
  wire [7:0] d        = in_reset ? 8'h00 : wr_data;

  wire [VOICES-1:0] sq;

  genvar v;
  generate
    for (v = 0; v < VOICES; v = v + 1) begin : g_voice
      wire [2:0] p_hi;
      wire [7:0] p_lo;
      latch #(3) l_hi (.en(wr_gate[2*v]   | in_reset), .d(d[2:0]), .q(p_hi));
      latch #(8) l_lo (.en(wr_gate[2*v+1] | in_reset), .d(d),      .q(p_lo));
      wire [10:0] period = {p_hi, p_lo};

      reg [10:0] cnt;
      reg        q;
      always @(posedge clk) begin
        if (!rst_n) begin
          cnt <= 11'd0;
          q   <= 1'b0;
        end else if (tick) begin
          if (period == 11'd0) begin
            cnt <= 11'd0;
            q   <= 1'b0;
          end else if (cnt == 11'd0) begin
            cnt <= period;
            q   <= ~q;
          end else begin
            cnt <= cnt - 11'd1;
          end
        end
      end
      assign sq[v] = q;
    end
  endgenerate

  generate
    if (VOICES == 1) begin : g_direct
      always @(posedge clk) begin
        if (!rst_n) out <= 1'b0;
        else        out <= sq[0];
      end
    end else begin : g_mix
      localparam AW = $clog2(VOICES + 1) + 1;
      integer i;
      reg [AW-1:0] sum;
      always @* begin
        sum = {AW{1'b0}};
        for (i = 0; i < VOICES; i = i + 1) sum = sum + {{(AW-1){1'b0}}, sq[i]};
      end

      reg  [AW-1:0] acc;
      wire [AW-1:0] nxt  = acc + sum;
      wire          over = nxt >= VOICES;

      always @(posedge clk) begin
        if (!rst_n) begin
          acc <= {AW{1'b0}};
          out <= 1'b0;
        end else begin
          acc <= over ? nxt - VOICES[AW-1:0] : nxt;
          out <= over;
        end
      end
    end
  endgenerate
endmodule
