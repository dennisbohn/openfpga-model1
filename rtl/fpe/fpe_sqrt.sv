// SPDX-License-Identifier: GPL-3.0-or-later
//
// fpe_sqrt: IEEE-754 single-precision square root, rounded to nearest, for the float engine
// (rtl/fpe/fpe.sv). MAME normalizes normals and the light with glm::normalize, which divides
// by the host's correctly rounded sqrtf; a Newton approximation agrees almost always, this
// agrees always.
//
// The same handshake as the MiSTer core's fp_div: in_valid is taken when not busy, out_valid
// lasts one clock. One root bit per clock, restoring: 25 bits (24 of the result and one to
// round with) and two clocks around them, 27 clocks in all, fewer than a division.
//
// Rounding: an exact square root never lies halfway between two floats, so the result is
// rounded up exactly when the 25th bit is one; the remainder is not needed.
// Special values as the float units of this engine treat them: a denormal input counts as
// zero, sqrt(+-0) = +-0, sqrt(+inf) = +inf, a NaN or a negative number gives 0x7fc00000.
module fpe_sqrt (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        in_valid,
    input  logic [31:0] a,
    output logic        busy,
    output logic        out_valid,
    output logic [31:0] result
);

  logic        run;
  logic [4:0]  n;               // root bits still to make
  logic [49:0] rad;             // the radicand's bits not yet brought down, two per step
  logic [26:0] rem;             // partial remainder
  logic [24:0] q;               // root so far
  logic [7:0]  ex;              // the result's biased exponent

  assign busy = run;

  wire [26:0] rem_s = {rem[24:0], rad[49:48]};
  wire [26:0] trial = {q, 2'b01};
  wire        take  = rem_s >= trial;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      run <= 1'b0; out_valid <= 1'b0;
    end else begin
      out_valid <= 1'b0;
      if (in_valid && !run) begin
        if (a[30:23] == 8'd0) begin                         // zero or denormal
          result <= {a[31], 31'd0}; out_valid <= 1'b1;
        end else if (a[31] || (a[30:23] == 8'hff && a[22:0] != 23'd0)) begin
          result <= 32'h7fc00000; out_valid <= 1'b1;        // negative or NaN
        end else if (a[30:23] == 8'hff) begin
          result <= 32'h7f800000; out_valid <= 1'b1;        // +inf
        end else begin
          // significand 1.m; for an odd unbiased exponent one bit more to the left, so
          // that the radicand's exponent is even: s in [1, 4), root in [1, 2)
          run <= 1'b1;
          n   <= 5'd25;
          rem <= '0;
          q   <= '0;
          rad <= a[23] ? {1'b0, 1'b1, a[22:0], 25'd0} : {1'b1, a[22:0], 26'd0};
          // biased exponent e: unbiased e - 127, result (e - 127) / 2 rounded down + 127
          ex  <= (a[30:23] >> 1) + 8'd63 + {7'd0, a[23]};
        end
      end else if (run) begin
        if (n != 5'd0) begin
          rem <= take ? rem_s - trial : rem_s;
          q   <= {q[23:0], take};
          rad <= {rad[47:0], 2'b00};
          n   <= n - 5'd1;
        end else begin
          // q = 1 m22..m0 g: round up when g is one; a carry out of the mantissa raises the
          // exponent (the root of a number below 4 stays below 2, so it cannot overflow)
          result    <= {1'b0, ex, 23'd0} + {9'd0, q[23:1]} + {31'd0, q[0]};
          out_valid <= 1'b1;
          run       <= 1'b0;
        end
      end
    end
  end

endmodule
