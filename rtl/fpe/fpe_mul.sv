// SPDX-License-Identifier: GPL-3.0-or-later
//
// fpe_mul: the geometry engines' float multiplier (rtl/fpe/fpe.sv), two register stages instead of fp_mul's
// four (2026-11-22). The arithmetic is fp_mul's (the MiSTer core's rtl/tgp/fp_mul.sv, which the coprocessor
// keeps): the same expressions, so the same results bit for bit; only its stages 2-4 (normalise, round,
// pack) are one here. fp_mul measured 114-117 MHz alone and had its extra stages only to match the adder's
// latency; the engine's float results waited for the adder's seven words, the multiplier's now arrive after
// four (tools/fpe_ucode.py FP_LAT_MUL), which shortens every chain of the geometry with a product in it.
//
//   stage 1  unpack and the 24x24 significand multiply (one DSP block, 27x27 mode)
//   stage 2  normalise, round to nearest even, pack (denormal results flushed, as fp_mul)
//
// Float to integer (f2i, 2026-11-23) goes through the same multiplier instead of a shifter of its own: b's
// significand times a power of two is b shifted, and the integer (fp_to_int's: truncated, 80000000 for what
// does not fit, 0 below 1) is picked out of the product.
//
// No valid or flags: the engine's tags say when the result is written. result is a's * b's of two clocks
// before.
`default_nettype none

module fpe_mul (
  input  logic        clk,
  input  logic [31:0] a,
  input  logic [31:0] b,
  input  logic        f2i,          // b to an integer (a is not used)
  output logic [31:0] result
);

  // ------------------------------------------------------------- unpack (fp_mul's)
  wire        a_sign = a[31], b_sign = b[31];
  wire [7:0]  a_exp  = a[30:23], b_exp = b[30:23];
  wire [22:0] a_frac = a[22:0], b_frac = b[22:0];
  wire a_is_den  = (a_exp == 8'h00) && (a_frac != 23'd0);
  wire b_is_den  = (b_exp == 8'h00) && (b_frac != 23'd0);
  wire a_is_zero = (a_exp == 8'h00) && (a_frac == 23'd0);
  wire b_is_zero = (b_exp == 8'h00) && (b_frac == 23'd0);
  wire a_is_inf  = (a_exp == 8'hff) && (a_frac == 23'd0);
  wire b_is_inf  = (b_exp == 8'hff) && (b_frac == 23'd0);
  wire a_is_nan  = (a_exp == 8'hff) && (a_frac != 23'd0);
  wire b_is_nan  = (b_exp == 8'hff) && (b_frac != 23'd0);
  wire [23:0] a_sig = a_is_den ? {1'b0, a_frac} : {1'b1, a_frac};
  wire [23:0] b_sig = b_is_den ? {1'b0, b_frac} : {1'b1, b_frac};
  wire signed [10:0] a_e_eff = (a_exp == 8'h00) ? 11'sd1 : $signed({3'b000, a_exp});
  wire signed [10:0] b_e_eff = (b_exp == 8'h00) ? 11'sd1 : $signed({3'b000, b_exp});

  // ------------------------------------------------------------ stage 1
  // float to integer: e = b's exponent - 127; 0..23: the product b_sig << e holds the integer from bit 23,
  // 24..30: b_sig << (e - 8) holds it from bit 15
  wire [4:0]  fe   = b_exp[4:0] + 5'd1;
  wire [4:0]  fs   = {fe[4], fe[3] && !fe[4], fe[2:0]};
  wire [23:0] m_a  = f2i ? 24'd1 << fs : a_sig;
  logic       s1_f2i, s1_fhi, s1_fzero, s1_fsat;
  logic               s1_sign, s1_zero, s1_inf, s1_nan;
  logic signed [10:0] s1_exp;
  logic [47:0]        s1_prod;
  always_ff @(posedge clk) begin
    s1_sign <= f2i ? b_sign : a_sign ^ b_sign;
    s1_f2i  <= f2i;
    s1_fhi  <= fe[4:3] == 2'b11;
    s1_fzero <= b_exp < 8'd127;
    s1_fsat  <= b_exp > 8'd157;
    s1_exp  <= a_e_eff + b_e_eff - 11'sd127;
    s1_prod <= m_a * b_sig;
    s1_nan  <= (a_is_nan | b_is_nan) | (a_is_inf & b_is_zero) | (b_is_inf & a_is_zero);
    s1_inf  <= (a_is_inf | b_is_inf) & ~(a_is_zero | b_is_zero);
    s1_zero <= (a_is_zero | b_is_zero) & ~(a_is_inf | b_is_inf);
  end

  // ------------------------------------------------------------ stage 2: normalise, round, pack
  // a product of two [1,2) significands lies in [1,4): bit 47 set needs one right shift
  wire               norm_shift = s1_prod[47];
  wire [47:0]        norm_prod  = norm_shift ? s1_prod : (s1_prod << 1);
  wire signed [10:0] norm_exp   = s1_exp + (norm_shift ? 11'sd1 : 11'sd0);
  wire [22:0] frac_pre  = norm_prod[46:24];
  wire        guard     = norm_prod[23];
  wire        round_bit = norm_prod[22];
  wire        sticky    = |norm_prod[21:0];
  wire        round_up  = guard & (round_bit | sticky | frac_pre[0]);          // nearest, ties to even
  wire [23:0]        frac_rnd   = {1'b0, frac_pre} + {23'd0, round_up};
  wire signed [10:0] exp_rnd    = norm_exp + (frac_rnd[23] ? 11'sd1 : 11'sd0);
  wire [22:0]        frac_final = frac_rnd[23] ? 23'd0 : frac_rnd[22:0];
  wire ovf = exp_rnd >= 11'sd255;
  wire unf = exp_rnd <= 11'sd0;
  wire [31:0] f_mag = s1_fhi ? {1'b0, s1_prod[45:15]} : {7'd0, s1_prod[47:23]};
  always_ff @(posedge clk) begin
    if (s1_f2i)       result <= s1_fzero ? 32'd0 : s1_fsat ? 32'h80000000 : s1_sign ? -f_mag : f_mag;
    else if (s1_nan)  result <= 32'h7fc00000;                      // quiet NaN
    else if (s1_inf)  result <= {s1_sign, 8'hff, 23'd0};
    else if (s1_zero) result <= {s1_sign, 8'h00, 23'd0};
    else if (ovf)     result <= {s1_sign, 8'hff, 23'd0};
    else if (unf)     result <= {s1_sign, 8'h00, 23'd0};          // (denormal results flushed, as fp_mul)
    else              result <= {s1_sign, exp_rnd[7:0], frac_final};
  end

endmodule

`default_nettype wire
